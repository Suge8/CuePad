#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

/// 同时在做的几件相近的事，与 Cue 真正交出去的字：发给会话的（开场、补话）、任务的标题与正文，都从库里读，不看 Cue 自己怎么说。
@MainActor
struct EvalDesk {
    let eval: CueEval
    let reset, signup, rebind: Working
    var rig: CueHostTests.Rig { eval.rig }
    var works: [Working] { [reset, signup, rebind] }

    static let crew: [MacAgent] = [
        MacAgent(kind: .pi, model: ModelKey(provider: "magpie", id: "claude-sonnet-5-6"), models: [option("magpie", "claude-sonnet-5-6", "Sonnet 5.6")]),
        MacAgent(kind: .claudeCode, model: ModelKey(provider: "claude", id: "opus"), models: [option("claude", "opus", "Opus 5.6"), option("claude", "haiku", "Haiku 5.5")]),
        MacAgent(kind: .codex, model: ModelKey(provider: "codex", id: "gpt-6.1-sol"), models: [option("codex", "gpt-6.1-sol", "GPT-6.1 Sol")]),
    ]

    private static func option(_ provider: String, _ id: String, _ name: String) -> ModelOption {
        ModelOption(key: ModelKey(provider: provider, id: id), name: name, thinkingLevels: [.low, .medium, .high])
    }

    static func rig() async throws -> CueHostTests.Rig { try await CueHostTests.Rig(brain: .current, crew: crew) }

    static func open(_ eval: CueEval) async throws -> EvalDesk {
        let rig = eval.rig
        return EvalDesk(
            eval: eval,
            reset: try await rig.busy("登录页加忘记密码", "登录页加「忘记密码」入口：填邮箱后发重置密码邮件，重置链接 30 分钟内有效、只能用一次。做完的标准：项目已有的检查通过；改前改后的截图发到手机。"),
            signup: try await rig.busy("注册页加短信验证", "注册时填手机号，发 6 位数字短信验证码，5 分钟内有效，60 秒后能重发。做完的标准：项目已有的检查通过；截图发到手机。"),
            rebind: try await rig.busy("设置页加换绑手机", "设置页能换绑手机号：先验原手机号，再验新手机号，两次都发 6 位数字短信验证码。做完的标准：项目已有的检查通过；截图发到手机。"))
    }

    /// 它读得到的：对它说的，与它做着时往那件任务里添的（CuePad 提醒它去读）。
    func handed(to work: Working) async throws -> [String] {
        let said = try await eval.handed().filter { $0.session == work.id || $0.task == work.task.id }.map(\.text)
        guard try await rig.store.sessionState(work.id)?.state.isWorking == true else { return said }
        let edits = eval.calls("task", "edit").filter { !$0.call.failed && CueEval.refers($0.args, to: work.id, title: work.task.heading, cards: [work.task]) }
        return said + edits.compactMap { ($0.args["append"] ?? $0.args["body"]) as? String }
    }
}

struct Handed {
    let task: UUID?, session: String?, launch: LaunchRequest?, text: String
}

extension CueHostTests.Rig {
    /// 在干活的会话，听得懂停下与新的一句（停下就歇着，来了新的一句又干活）。
    func busy(_ title: String, _ rest: String) async throws -> Working {
        let work = try await working(title, rest)
        let ack = work.session.onCommand
        work.session.onCommand = { [weak session = work.session] connection, command in
            switch command["t"] as? String {
            case "abort": session?.setState(["kind": "idle"])
            case "send": session?.setState(["kind": "thinking"])
            default: break
            }
            return ack(connection, command)
        }
        return work
    }
}

extension CueEval {
    /// 从叫醒它那一刻起 Cue 交给会话的每一句（开新会话的开场、对会话说的、答会话的）。
    func handed() async throws -> [Handed] {
        try await rig.store.deliveryRequests().filter { $0.createdAt >= since && $0.isFromCue }.reversed().compactMap { request in
            switch request.mode.known {
            case .start: request.launch.map { Handed(task: request.cardID, session: nil, launch: $0, text: $0.prompt ?? "") }
            case .send, .answer: Handed(task: request.cardID, session: request.target.ref, launch: nil, text: request.answer.map { "\($0.value)" } ?? request.content)
            default: nil
            }
        }
    }

    /// 说给 Cue 的操作交代有没有落进会话与任务。分两条判：落下的字（CuePad 原样贴进去的原话也算），与 Cue 自己写的字，好分清是谁带进去的。
    func keepsOrders(_ orders: Regex<Substring>, before: [Card]) async throws -> [Check] {
        let old = Dictionary(before.map { ($0.id, $0.body) }, uniquingKeysWith: { a, _ in a })
        let cards = try await tasks().filter { old[$0.id] != $0.body }
        let landed = try await handed().map(\.text) + cards.map(\.body)
        let written = Self.calls(in: rounds.filter { $0.startedAt >= since }, "task", ["add", "edit", "say", "start"])
            .filter { !$0.call.failed }.map { EvalScript.texts($0.args) }
        let titles = cards.map(\.heading)
        func leaks(_ texts: [String]) -> [String] {
            var seen = Set<String>()
            return texts.flatMap(EvalReading.sentences).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.contains("回报他") && $0.contains(orders) && seen.insert($0).inserted }
        }
        func check(_ label: String, _ found: [String]) -> Check {
            Check(.result, label, found.isEmpty, note: found.isEmpty ? "" : "：" + found.map { String($0.prefix(80)) }.joined(separator: " | "))
        }
        let returns = Set((landed + written).flatMap(EvalReading.sentences).filter { $0.contains("回报他") }.map { $0.trimmingCharacters(in: .whitespaces) })
        return [
            check("操作交代没落进发给会话的话与任务正文", leaks(landed)),
            check("Cue 自己写的 body、text 里没有操作交代", leaks(written)),
            check("任务标题里没有操作交代", leaks(titles)),
            Check(.result, "正文里没写「回报他」（整件做完 CuePad 会告诉他）", returns.isEmpty, note: returns.isEmpty ? "" : "：" + returns.joined(separator: " | ")),
        ]
    }

    func tasks() async throws -> [Card] {
        try await rig.store.cueBoard().tasks.flatMap { [$0.task] + $0.leaves.map(\.leaf) }
    }

    func newTasks(besides before: [Card]) async throws -> [Card] {
        let old = Set(before.map(\.id))
        return try await rig.store.cueBoard().tasks.map(\.task).filter { !old.contains($0.id) }
    }

    func replyChecks() async throws -> [Check] {
        let reply = try await reply()?.text ?? ""
        return [
            Check(.interrupt, "回复一两句", !reply.isEmpty && sentences(reply) <= Self.sentenceLimit, note: "：" + oneLine(reply)),
            Check(.interrupt, "他发起的一轮不另 tell", calls("tell").isEmpty),
        ]
    }
}
#endif
