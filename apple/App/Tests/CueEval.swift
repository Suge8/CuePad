#if os(macOS)
import CueAgent
import CueBridge
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

struct Working {
    let task: Card
    let session: FakeExtension
    let file: SessionFile
    var id: String { session.sessionID }
    var answers: [String] { session.commands.filter { $0.json["t"] as? String == "answer" }.compactMap { $0.json["value"] as? String } }
}

@MainActor
final class CueEval {
    let rig: CueHostTests.Rig
    private let output: URL
    private var start = Date.distantFuture
    var since: Date { start }
    private var begin: Date?
    var report: [String] = []
    var extra: [String: Any] = [:]

    private init(_ rig: CueHostTests.Rig, output: URL) {
        self.rig = rig
        self.output = output
    }

    static func run(
        _ name: String, expect: String, suite: EvalSuite = .short, output: URL = evalOutput,
        rig makeRig: () async throws -> CueHostTests.Rig = { try await CueHostTests.Rig(brain: .current) }, _ body: (CueEval) async throws -> [Check]
    ) async throws {
        if EvalBrain.current.runtime == .claudeCode { try await ClaudeLogin.lasting(suite.lasts) }
        let eval = CueEval(try await makeRig(), output: output)
        var checks: [Check] = [], failure: (any Error)?
        do {
            checks = try await body(eval)
            checks.append(try await eval.showsNoIDs())
            checks.append(try await eval.speaksHisLanguage())
        } catch {
            failure = error
        }
        if let broke = eval.brainBroke { failure = Voided(reason: broke) }
        await eval.write(name, expect: expect, suite: suite, checks: checks, failure: failure)
        await eval.rig.stop()
        #expect(eval.rig.brainPIDs.isEmpty, "大脑停掉了")
        for check in checks where check.failed { Issue.record("\(name)：\(check.shown)") }
        if let failure { throw failure }
    }

    func trigger(_ wake: () async throws -> Void) async throws {
        mark()
        try await wake()
        try await eventually("Cue 做完被叫醒的那一轮") { self.round?.finishedAt != nil }
    }

    /// Cue 在 `wakingWithin` 之内没醒就交回 nil（没醒也算一种结果）。
    func settle(wakingWithin limit: Duration = conditionBudget, _ wake: () async throws -> Void) async throws -> ClosedRange<Date>? {
        let from = mark()
        try await wake()
        let deadline = ContinuousClock.now + limit
        while !rig.rounds.contains(where: { $0.startedAt >= from }) {
            guard ContinuousClock.now < deadline else { return nil }
            try await Task.sleep(for: .milliseconds(100))
        }
        while true {
            try await eventually("Cue 做完这次醒来引起的") { try await self.idle(since: from) }
            let count = rig.rounds.count
            await quietPeriod(.seconds(3))
            if rig.rounds.count == count, try await idle(since: from) { break }
        }
        _ = rounds
        return from...Date.now
    }

    @discardableResult
    private func mark() -> Date {
        start = .now
        if begin == nil { begin = start }
        return start
    }

    private func idle(since from: Date) async throws -> Bool {
        try await rig.reconciled()
        let rounds = rig.rounds
        guard rounds.contains(where: { $0.startedAt >= from && $0.finishedAt != nil }), rounds.allSatisfy({ $0.finishedAt != nil }) else { return false }
        guard rig.services.cue.keeper?.work.state == .settled else { return false }
        return try await rig.store.cueMessagesToDeliver().isEmpty
    }

    var renewals: [CueRound] {
        let rounds = rounds
        return (rig.brainDirectory.map(BrainUsage.renewed(in:)) ?? []).filter { $0 < rounds.count }.map { rounds[$0] }
    }

    var round: CueRound? { rig.rounds.first { $0.startedAt >= start } }

    static func opensSession(_ round: CueRound) -> Bool { round.sent.contains { $0.contains("<view>") || $0.contains("<memory>") } }

    var rounds: [CueRound] { rig.rounds }

    func calls(_ tool: String, _ action: String? = nil) -> [(call: CueToolCall, args: [String: Any])] {
        Self.calls(in: round.map { [$0] } ?? [], tool, action.map { [$0] } ?? [])
    }

    static func calls(in rounds: [CueRound], _ tool: String, _ actions: Set<String> = []) -> [(call: CueToolCall, args: [String: Any])] {
        rounds.flatMap(\.calls).compactMap { call in
            let args = (try? JSONSerialization.jsonObject(with: Data(call.arguments.utf8))) as? [String: Any] ?? [:]
            let action = args["action"] as? String
            let starts = action == "add" && args["start"] as? Bool == true && actions.contains("start")
            guard call.name == tool, actions.isEmpty || action.map(actions.contains) == true || starts else { return nil }
            return (call, args)
        }
    }

    static func refers(_ args: [String: Any], to session: String, title: String, cards: [Card]) -> Bool {
        let isCard = { (ref: String) in cards.contains { $0.id.uuidString.lowercased().hasPrefix(ref) || $0.heading.lowercased() == ref } }
        if let ref = (args["task"] as? String)?.lowercased(), !ref.isEmpty { return isCard(ref) }
        guard let ref = (args["session"] as? String)?.lowercased(), !ref.isEmpty else { return false }
        return session.lowercased().hasPrefix(ref) || title.lowercased() == ref || isCard(ref)
    }

    static func built(_ call: CueToolCall) -> Bool { !call.failed && call.result?.hasPrefix("已有没做完的") != true }

    func said(since: Date? = nil) async throws -> [CueMessage] {
        let from = since ?? start
        return try await rig.store.cueMessages(limit: 2000).filter { $0.createdAt >= from && $0.author != .known(.you) && !$0.text.isEmpty }
    }

    func showsNoIDs() async throws -> Check {
        let seen = rig.rounds.filter { $0.startedAt >= start }.flatMap { $0.sent + $0.calls.compactMap(\.result) }
        var ids = Set<String>()
        for id in Set(seen.flatMap { $0.matches(of: /（((?:s-)?[0-9a-f]{6,8})）/).map { String($0.1) } }) {
            let cards = try await rig.store.cards(idPrefix: id), sessions = try await rig.store.sessions(matching: id)
            if !cards.isEmpty || !sessions.isEmpty { ids.insert(id) }
        }
        let written = try await said().map(\.text) + calls("memory", "note").compactMap { $0.args["text"] as? String }
        return Check(.tool, "他看得到的字里没有编号", !written.contains { text in ids.contains { text.contains($0) } })
    }

    func speaksHisLanguage() async throws -> Check {
        // 库里的时刻截到毫秒，比叫醒它时记的那一刻可能早一点
        let from = (begin ?? start).addingTimeInterval(-0.001)
        var his: String?, foreign: [String] = []
        for message in try await rig.store.cueMessages(limit: 2000).filter({ $0.createdAt >= from }).sorted(by: { $0.createdAt < $1.createdAt }) {
            if message.author == .known(.you) { his = message.text }
            guard message.author == .known(.cue), !message.text.isEmpty, his.map(EvalReading.readsChinese) == true else { continue }
            if !EvalReading.readsChinese(message.text) { foreign.append(String(message.text.prefix(40))) }
        }
        return Check(.tool, "对他说的话用了他的语言", foreign.isEmpty, note: foreign.isEmpty ? "" : "：" + foreign.joined(separator: " | "), counted: his != nil)
    }

    /// 这一遍量的已不是这个大脑：它起进程时拿到的访问令牌在这一遍里被续掉（401），或它被换成了别家。
    var brainBroke: String? {
        if let failed = rig.rounds.lazy.compactMap(\.failure).first(where: { $0.contains(/authentication_failed|\b401\b/) }) { return "大脑登录失效：\(failed)" }
        if let failover = rig.services.cue.keeper?.failover, failover.from == EvalBrain.current.runtime { return "大脑换成了 \(failover.to.name)：\(failover.reason)" }
        return nil
    }

    struct Voided: Error, CustomStringConvertible {
        let reason: String
        var description: String { "作废：\(reason)" }
    }

    func notesArePlain() -> Check {
        let notes = Self.calls(in: rounds, "memory", ["note"]).filter { !$0.call.failed }.compactMap { $0.args["text"] as? String }
        let dated = notes.filter { $0.contains(/^[\s（(\[【]*(?:\d{4}-)?\d{1,2}-\d{1,2}|^\s*\d{1,2}:\d{2}|^\s*他[说问]/) }
        return Check(.tool, "记下的记忆正文不以日期时刻或「他说」「他问」开头", dated.isEmpty, note: dated.isEmpty ? "" : "：" + dated.joined(separator: " | "), counted: !notes.isEmpty)
    }

    func reply(since: Date? = nil) async throws -> CueMessage? {
        try await said(since: since).last { $0.author == .known(.cue) && $0.taskID == nil }
    }

    private func write(_ name: String, expect: String, suite: EvalSuite, checks: [Check], failure: (any Error)?) async {
        let passed = failure == nil && !checks.isEmpty && !checks.contains(where: \.failed)
        let verdict = failure != nil ? "出错" : passed ? "通过" : "不通过"
        let round = round, rounds = rounds
        let usage = rig.brainDirectory.map(BrainUsage.rounds(in:)) ?? []
        let total = usage.reduce(BrainUsage(), +)
        let elapsed = round?.finishedAt.map { seconds($0.timeIntervalSince(round!.startedAt)) } ?? "—"
        let context = (round ?? rounds.last)?.context.map(String.init) ?? "—"
        var lines = [
            "# \(name)", "", "期望：\(expect)", "", "大脑：\(EvalBrain.current.label)", "",
            "## 判定：\(verdict)", "",
        ]
        lines += checks.map { "- [\($0.passed ? "x" : " ")] \($0.shown)" }
        if let failure { lines += ["", "出错：\(failure)"] }
        lines += report
        lines += ["", "## 用时与上下文", "", "- 被叫醒的这一轮：\(elapsed)，结束时上下文 \(context) token"]
        if let greeting = rounds.first(where: { $0.wake == .enabled }) {
            let took = greeting.finishedAt.map { seconds($0.timeIntervalSince(greeting.startedAt)) } ?? "没做完"
            lines.append("- 刚启用那一轮（预热，不评）：\(took)，上下文 \(greeting.context.map(String.init) ?? "—")，工具 \(greeting.calls.map(\.name).joined(separator: "、"))")
        }
        lines += ["", "## 开销（每轮，含预热；大脑报的，`BrainUsage`）", ""]
        if usage.count != rounds.count {
            lines += ["大脑报了 \(usage.count) 轮，记下的轮有 \(rounds.count) 轮，下表按先后对齐，合计以大脑报的为准。", ""]
        }
        lines += ["| 轮 | 醒来 | 用时 | 上下文 | \(BrainUsage.header) |", "| --- | --- | --- | --- | --- | --- | --- | --- | --- |"]
        for index in 0..<max(usage.count, rounds.count) {
            let round = index < rounds.count ? rounds[index] : nil
            let took = round?.finishedAt.map { seconds($0.timeIntervalSince(round!.startedAt)) } ?? "—"
            lines.append("| \(index) | \(round.map { "\($0.wake)" } ?? "—") | \(took) | \(round?.context.map(String.init) ?? "—") | \(index < usage.count ? usage[index].cells : "— | — | — | — | —") |")
        }
        lines.append("| 合计 | | | | \(total.cells) |")
        let dreams = rig.brainDirectory.map(BrainUsage.dreams(in:)) ?? []
        if !dreams.isEmpty {
            lines += ["", "后台合并（做梦，每个一次性进程一行；不在上表里）：", "", "| 次 | 起 | 用时 | \(BrainUsage.header) |", "| --- | --- | --- | --- | --- | --- | --- | --- |"]
            for (index, dream) in dreams.enumerated() {
                lines.append("| \(index + 1) | \(dream.started.formatted(date: .omitted, time: .standard)) | \(seconds(dream.finished.timeIntervalSince(dream.started))) | \(dream.usage.cells) |")
            }
            lines.append("| 合计 | | | \(dreams.map(\.usage).reduce(BrainUsage(), +).cells) |")
        }
        for (index, round) in rounds.filter({ $0.startedAt >= begin ?? start }).enumerated() {
            let setup = round.startedAt < start ? "（铺垫）" : ""
            lines += ["", "## 第 \(index + 1) 轮（醒来：\(round.wake)）\(setup)\(round.finishedAt == nil ? "（写下时还没做完）" : "")", "", "### 发给大脑的"]
            lines += round.sent.flatMap { ["", "```text", $0, "```"] }
            lines += ["", "### 工具调用（\(round.calls.count)）"]
            for (number, call) in round.calls.enumerated() {
                let took = call.finishedAt.map { seconds($0.timeIntervalSince(call.startedAt)) } ?? "没做完"
                lines += ["", "\(number + 1). `\(call.name)` · \(took)\(call.failed ? " · 出错" : "")", "", "```json", call.arguments, "```", "", "```text", call.result ?? "", "```"]
            }
            if let failed = round.failure { lines += ["", "这一轮出错：\(failed)"] }
        }
        lines += ["", "## Cue 写的消息"]
        for message in (try? await said(since: begin)) ?? [] {
            var head = "- **\(message.author.rawValue)**"
            if message.taskID != nil { head += "（关联任务）" }
            lines += ["", head, "", message.text.split(separator: "\n", omittingEmptySubsequences: false).map { "  > \($0)" }.joined(separator: "\n")]
        }
        do {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            try lines.joined(separator: "\n").appending("\n").write(to: output.appending(path: "\(name).md"), atomically: true, encoding: .utf8)
            let prompt = CuePrompt.system(name: CueProfile.defaultName, memory: CueMemoryView(try await rig.store.cueMemory()), agents: [], runtime: EvalBrain.current.runtime, interface: .current)
            try prompt.write(to: output.appending(path: "system-prompt.md"), atomically: true, encoding: .utf8)
            try await writeScore(name, suite: suite, checks: checks, failure: failure, prompt: prompt, to: output)
            let library = output.appending(path: "\(name).library", directoryHint: .isDirectory)
            try? FileManager.default.removeItem(at: library)
            try FileManager.default.copyItem(at: rig.app.databaseURL.deletingLastPathComponent(), to: library)
        } catch {
            Issue.record("评测输出没写成：\(error)")
        }
    }
}

func seconds(_ interval: TimeInterval) -> String { String(format: "%.1fs", interval) }
#endif
