#if os(macOS)
import CueStore
import Darwin
import Foundation
import Synchronization
import SwiftUI
import Testing
@testable import CuePad

/// 选的模型用不了时值班怎么办（真 Pi + 假模型；CueModel 对它不供的模型回 404，像真提供方）。出错时把时间线带进失败信息。
@MainActor
@Suite(.releasesLibraries, .pinnedPi, .serialized)
struct CueModelUnusableTests {
    nonisolated final class Once: Sendable {
        private let left = Mutex(1)
        func take() -> Bool { left.withLock { left in
            guard left > 0 else { return false }
            left -= 1
            return true
        } }
        var used: Bool { left.withLock { $0 == 0 } }
    }

    func say(_ text: String, to rig: CueHostTests.Rig, expecting reply: String) async throws {
        let workspace = Workspace(services: rig.services)
        workspace.cue.draft = ComposerDraft(text: text)
        await workspace.speak(to: .cue, from: Bindable(workspace.cue).draft) { $0.stored }.value
        try await rig.message(.cue, containing: reply)
    }

    final class Timeline {
        let start = ContinuousClock.now
        var lines: [String] = []
        var last = ""
        var pids: Set<pid_t> = []
        var most = 0
        func note(_ line: String) {
            guard line != last else { return }
            last = line
            let elapsed = (ContinuousClock.now - start).components
            lines.append(String(format: "%6.1fs ", Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18) + line)
        }
    }

    func watch(_ rig: CueHostTests.Rig, _ timeline: Timeline, for duration: Duration, skippingBackoff: Bool = true, until done: () async throws -> Bool = { false }) async throws {
        let end = ContinuousClock.now + duration
        while ContinuousClock.now < end {
            if skippingBackoff { rig.skipBackoff() }
            let brains = rig.brainPIDs
            timeline.pids.formUnion(brains)
            timeline.most = max(timeline.most, brains.count)
            let keeper = rig.services.cue.keeper
            timeline.note("state=\(keeper.map { "\($0.snapshot.state)" } ?? "nil") brains=\(brains) setbacks=\(keeper?.snapshot.setbacks.map(\.wake) ?? [])")
            if try await done() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    func settled(_ rig: CueHostTests.Rig) async throws -> Bool {
        guard let keeper = rig.services.cue.keeper, keeper.snapshot.state == .idle else { return false }
        let waiting = try await rig.store.cueMessagesToDeliver(), unanswered = try await rig.store.cueMessagesUnanswered()
        return waiting.isEmpty && unanswered.isEmpty
    }

    var keeperFile: (CueHostTests.Rig) -> String {
        { rig in (try? String(contentsOf: rig.app.directory.appending(path: "Library/Cue/keeper.json"), encoding: .utf8)) ?? "（没有）" }
    }

    @discardableResult
    func finish(_ rig: CueHostTests.Rig, _ timeline: Timeline, since: Date) async throws -> [CueMessage] {
        let talk = try await rig.store.cueMessages().filter { $0.createdAt >= since }
        timeline.lines.append("—— 这段时间的对话（answeredRequests 只列条数）")
        timeline.lines += talk.map { "\($0.author.rawValue)：\($0.text.prefix(300).replacingOccurrences(of: "\n", with: " ⏎ ")) [答了 \($0.answeredRequests?.count ?? -1)]" }
        timeline.lines.append("—— 设置里的模型：\(try await rig.store.cueProfile()?.model ?? "默认")")
        timeline.lines.append("—— 大脑请求过的模型（按先后，去重相邻）：\(rig.model.requests.map(\.model).reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } })")
        timeline.lines.append("—— 各模型请求次数：\(Dictionary(grouping: rig.model.requests.map(\.model), by: { $0 }).mapValues(\.count))")
        timeline.lines.append("—— 见过的大脑进程 \(timeline.pids.count) 个，同时最多 \(timeline.most) 个；keeper.json：\(keeperFile(rig))")
        return talk
    }

    func restartKeeper(_ rig: CueHostTests.Rig) async throws {
        try await rig.services.updateCue { $0.hostID = "mac-b" }
        try await eventually("这台的值班停下") { rig.services.cue.keeper == nil }
        let here = TestApp.hostID
        try await rig.services.updateCue { $0.hostID = here }
        try await eventually("这台的值班重新起来") { rig.services.cue.keeper != nil }
    }

    /// 起大脑时这家明说不认（Pi 不认识的提供方，报错退出），又赶上大脑刚死：改回默认、说明是哪个模型，而不是一直重起、只说“我起不来了”
    @Test func 大脑刚死就换到起大脑时不认的提供方_改回默认_答上_不一直重起() async throws {
        let rig = try await CueHostTests.Rig()
        let first = try #require(rig.brainPIDs.first)
        try await say("暗号是 PAPAYA", to: rig, expecting: "收到：暗号是 PAPAYA")
        let since = Date(), timeline = Timeline()
        kill(first, SIGKILL)
        try await rig.services.updateCue { $0.model = "nosuchprovider/x" }
        timeline.note("杀掉大脑，紧接着换到 nosuchprovider/x")
        try await watch(rig, timeline, for: .seconds(6))
        let asked = try await rig.store.addCueMessage(.you, text: "在吗").id
        timeline.note("他说：在吗")
        try await watch(rig, timeline, for: .seconds(15)) { try await rig.count("收到：在吗") > 0 }
        try await watch(rig, timeline, for: .seconds(3))
        let talk = try await finish(rig, timeline, since: since)
        #expect(try await rig.store.cueProfile()?.model == nil)
        #expect(try await rig.count("没换成 nosuchprovider/x") == 1, "\(timeline.lines)")
        #expect(try await rig.count("我起不来了") == 0)
        #expect(talk.count(where: { $0.text.contains("收到：在吗") && $0.answeredRequests?.contains(asked) == true }) == 1, "\(timeline.lines)")
        #expect(timeline.pids.count <= 4, "（杀掉的那个、杀后重起的、起不来的、改回后起的）重起了 \(timeline.pids.count) 个大脑：\(timeline.lines)")
        await rig.stop()
    }

    /// 大脑收下了、提供方却 404 的模型（Pi 表里有 fake-model-2）：第一句就改回默认重答，坏模型只被请求一次
    @Test func 大脑收下提供方却404的模型_第一句改回默认重答_之后每句照常() async throws {
        let rig = try await CueHostTests.Rig()
        rig.model.server.on({ $0.model == "fake-model-2" }) { _ in .fail("The model `fake-model-2` does not exist or you do not have access to it.", status: 404) }
        try await say("暗号是 PAPAYA", to: rig, expecting: "收到：暗号是 PAPAYA")
        let since = Date(), timeline = Timeline()
        try await rig.services.updateCue { $0.model = "fake/fake-model-2" }
        timeline.note("换到 fake/fake-model-2（Pi 表里有，提供方 404）")
        var ids: [String: UUID] = [:]
        for text in ["在吗", "还在吗", "第三句"] {
            try await Task.sleep(for: .seconds(2))
            ids[text] = try await rig.store.addCueMessage(.you, text: text).id
            timeline.note("他说：\(text)")
            try await watch(rig, timeline, for: .seconds(8)) { try await rig.count("收到：\(text)") > 0 }
        }
        try await watch(rig, timeline, for: .seconds(2))
        let talk = try await finish(rig, timeline, since: since)
        for (text, id) in ids {
            #expect(talk.count(where: { $0.text.contains("收到：\(text)") && $0.answeredRequests?.contains(id) == true }) == 1, "「\(text)」：\(timeline.lines)")
        }
        #expect(try await rig.count("没换成 fake/fake-model-2") == 1)
        #expect(try await rig.store.cueProfile()?.model == nil)
        #expect(rig.model.requests.count(where: { $0.model == "fake-model-2" }) == 1, "\(timeline.lines)")
        await rig.stop()
    }

    /// Pi 的模型表是起时读的：跑着时往 models.json 加的模型，就地换它不认，换个大脑就用上
    @Test func 跑着时加进Pi模型表的模型_换个大脑用上_不改回() async throws {
        let rig = try await CueHostTests.Rig()
        try await say("暗号是 PAPAYA", to: rig, expecting: "收到：暗号是 PAPAYA")
        let since = Date(), timeline = Timeline()
        let models = rig.app.piPaths.agentDirectory.appending(path: "models.json")
        let text = try String(contentsOf: models, encoding: .utf8)
        try text.replacingOccurrences(of: #"{"id":"fake-model-2""#, with: #"{"id":"fake-model-3","contextWindow":200000,"input":["text"]},{"id":"fake-model-2""#)
            .write(to: models, atomically: true, encoding: .utf8)
        timeline.note("models.json 加了 fake-model-3")
        try await Task.sleep(for: .seconds(2))
        try await rig.services.updateCue { $0.model = "fake/fake-model-3" }
        timeline.note("就地换到 fake/fake-model-3")
        try await watch(rig, timeline, for: .seconds(5))
        let asked = try await rig.store.addCueMessage(.you, text: "在吗").id
        try await watch(rig, timeline, for: .seconds(10)) { try await rig.count("收到：在吗") > 0 }
        let talk = try await finish(rig, timeline, since: since)
        #expect(!talk.contains { $0.text.contains("没换成") }, "\(timeline.lines)")
        #expect(try await rig.store.cueProfile()?.model == "fake/fake-model-3")
        #expect(talk.contains { $0.text.contains("收到：在吗") && $0.answeredRequests?.contains(asked) == true })
        #expect(rig.model.requests.last?.model == "fake-model-3")
        await rig.stop()
    }

    @Test func 跑成过的模型_值班重启后还记得_改回它() async throws {
        let rig = try await CueHostTests.Rig()
        try await rig.services.updateCue { $0.model = "fake/fake-model-2" }
        try await say("暗号是 PAPAYA", to: rig, expecting: "收到：暗号是 PAPAYA")
        let since = Date(), timeline = Timeline()
        timeline.note("fake-model-2 跑成一轮后 keeper.json：\(keeperFile(rig))")
        try await restartKeeper(rig)
        timeline.note("值班重启后 keeper.json：\(keeperFile(rig))")
        try await rig.services.updateCue { $0.model = "fake/no-such-model" }
        timeline.note("换到 fake/no-such-model")
        try await watch(rig, timeline, for: .seconds(3))
        let asked = try await rig.store.addCueMessage(.you, text: "在吗").id
        try await watch(rig, timeline, for: .seconds(15)) { try await rig.count("收到：在吗") > 0 }
        let talk = try await finish(rig, timeline, since: since)
        let reverted = talk.first { $0.text.contains("没换成 fake/no-such-model") }
        #expect(reverted?.text.contains("改回 fake/fake-model-2") == true, "\(timeline.lines)")
        #expect(try await rig.store.cueProfile()?.model == "fake/fake-model-2")
        #expect(talk.count(where: { $0.text.contains("收到：在吗") && $0.answeredRequests?.contains(asked) == true }) == 1)
        await rig.stop()
    }
}
#endif
