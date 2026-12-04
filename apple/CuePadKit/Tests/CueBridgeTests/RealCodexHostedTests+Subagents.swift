#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

extension RealCodexHostedTests {
    // MARK: 子代理（gpt-6-luna 一档的 `collaboration` 工具：spawn_agent、wait_agent）

    @Test func aSubagentShowsUpInTheRoster() async throws {
        try await withCodexRig(model: "gpt-6-luna") { rig in
            // 子代理先答完时，主会话下一步的末条消息是子代理的 FINAL_ANSWER 通知：认整段对话里的那句话，不认末条
            // 步数也数整段对话里的工具调用：FINAL_ANSWER 通知算新的一句话，`step` 会从 0 重数
            rig.model.on({ $0.said.contains { $0.contains("Spawn one subagent called pong") } }) { request in
                switch request.messages.filter({ !$0.calls.isEmpty }).count {
                case 0: .call("spawn_agent", ["task_name": "pong", "message": "Child task: pong. Reply with PONG.", "fork_turns": "none"])
                case 1: .call("wait_agent", ["timeout_ms": 30000])
                default: .say("The subagent said PONG")
                }
            }
            rig.model.on("Child task: pong") { _ in .say("PONG") }
            let id = try await open(rig, "token-3")
            let log = ChangeLog(rig.bridge)

            try await rig.bridge.send(SessionMessage(text: "Spawn one subagent called pong and tell me what it said."), to: id)
            try await eventually("这一轮做完") { rig.bridge.session(id: id)?.state == .settled && log.states.contains(.thinking) && log.states.last == .settled }
            #expect(log.settles == 1, "\(log.states)")
            let roster = try #require(rig.bridge.session(id: id)?.subagents)
            #expect(roster.map(\.name) == ["pong"])
            #expect(roster.first?.phase == .known(.done) && roster.first?.settledAt != nil)
            #expect(roster.first?.action.contains("PONG") == true)

            // 子代理自己的会话文件与主会话同层，会话索引里只有主会话
            let main = try #require(rig.bridge.session(id: id)?.sessionID)
            let files = try #require(FileManager.default.enumerator(at: rig.codex.home.appending(path: "sessions"), includingPropertiesForKeys: nil))
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "jsonl" }
            #expect(files.count == 2)
            let history = HistoryEventLog(HistoryIndexer(agent: .codex, paths: rig.codex.paths, files: scratchFiles) { _ in nil }!)
            try await eventually("回填完") { history.finishedBackfill }
            // 主会话文件在这一轮歇下后可能还在写，会多一次更新：只看更新了哪些会话
            #expect(Set(history.updates.map(\.checkpoint.sessionID)) == [main])
            let indexed = history.events.compactMap { if case .backfillFinished(let files?) = $0 { files } else { nil } }.first
            #expect(indexed?.map(\.lastPathComponent).allSatisfy { $0.contains(main) } == true && indexed?.count == 1)
        }
    }

    enum ChildTiming: String, CaseIterable, CustomTestStringConvertible {
        case asItHappens
        /// 父会话这一轮在跑时读不到子线程
        case unreadableWhileParentRuns
        /// 子线程的第一轮晚于父会话这一轮结束才开跑（`CodexReadFault.lateChild`）
        case startsAfterParentTurn
        /// 同上，且子线程的推送先于父会话报派出、先被认出（`CodexReadFault.lateSpawn`）
        case startsAfterParentTurnSeenFirst

        var testDescription: String { rawValue }
    }

    @Test(arguments: ChildTiming.allCases) func aSubagentLeftRunningIsReadBackBeforeSettling(child: ChildTiming) async throws {
        let fault: CodexReadFault.Mode? = switch child {
        case .asItHappens: nil
        case .unreadableWhileParentRuns: .whileParentRuns
        case .startsAfterParentTurn, .startsAfterParentTurnSeenFirst: .pass
        }
        try await withCodexRig(model: "gpt-6-luna", readFault: fault) { rig in
            rig.readFault?.lateChild = [.startsAfterParentTurn, .startsAfterParentTurnSeenFirst].contains(child)
            rig.readFault?.lateSpawn = child == .startsAfterParentTurnSeenFirst
            let gate = rig.model.gate()
            rig.model.on("Spawn one subagent called fruit") { request in
                request.step == 0
                    ? .call("spawn_agent", ["task_name": "fruit", "message": "Child task: fruit. Reply with BANANA.", "fork_turns": "none"])
                    : .say("DISPATCHED")
            }
            rig.model.on({ $0.said.contains { $0.contains("Spawn one subagent called fruit") } && $0.messages.contains { $0.text.contains("BANANA") } }) { _ in .say("BANANA") }
            rig.model.on("Child task: fruit", .held(gate, then: .say("BANANA")))
            let id = try await open(rig, "token-wake")
            let log = ChangeLog(rig.bridge)

            try await rig.bridge.send(SessionMessage(text: "Spawn one subagent called fruit and do not wait for it."), to: id)

            try await gate.reached()
            try await eventually("这一轮结束、在等子代理") { rig.bridge.session(id: id)?.state == .delegating && log.states.last == .delegating }
            #expect(log.settles == 0, "\(log.states)")
            #expect(rig.bridge.session(id: id)?.subagents.map(\.name) == ["fruit"])
            let delegating = try #require(rig.bridge.session(id: id))
            let dispatched = try #require(try rig.transcript(delegating).recap.answeredAt)

            let main = { (request: FakeRequest) in !request.isTitle && request.said.contains { $0.contains("Spawn one subagent called fruit") } }
            let asked = rig.model.requests.filter(main).count
            gate.open()
            // 只断言 CuePad 补开了一轮、请求发到了模型：那一轮里看不看得到子代理的结果取决于 Codex 先发子线程的 turn/completed、后把结果入队（#144），等 #144 做了再改回断言结果
            try await eventually("补了一轮后歇下") {
                rig.model.requests.filter(main).count > asked && rig.bridge.session(id: id)?.state == .settled && log.states.last == .settled
            }
            #expect(log.settles == 1, "\(log.states)")
            let settled = try #require(rig.bridge.session(id: id))
            let turn = try #require(settled.turnStartedAt), answered = try #require(try rig.transcript(settled).recap.answeredAt)
            #expect(dispatched < turn && turn <= answered, "\(dispatched) \(turn) \(answered)")
            let roster = try #require(rig.bridge.session(id: id)?.subagents)
            #expect(roster.map(\.name) == ["fruit"] && roster.first?.phase == .known(.done))
        }
    }

    /// 刚派出、第一轮晚于父会话这一轮结束才开跑的子代理算在跑；它随后被叫停或出错，父会话照样歇下，不停在"在等子代理"
    @Test(arguments: [SubagentPhase.interrupted, .failed]) func aSubagentStartingLateThatEndsBadlyLetsTheParentSettle(ends: SubagentPhase) async throws {
        try await withCodexRig(model: "gpt-6-luna", readFault: .pass) { rig in
            rig.readFault?.lateChild = true
            rig.model.on("Spawn one subagent called fruit") { request in
                switch request.step {
                case 0: .call("spawn_agent", ["task_name": "fruit", "message": "Child task: fruit. Reply with BANANA.", "fork_turns": "none"])
                case 1 where ends == .interrupted: .call("interrupt_agent", ["target": "fruit"])
                default: .say("DISPATCHED")
                }
            }
            rig.model.on("Child task: fruit", ends == .failed ? .fail("boom") : .hang)
            let id = try await open(rig, "token-late")

            try await rig.bridge.send(SessionMessage(text: "Spawn one subagent called fruit and do not wait for it."), to: id)
            try await eventually("子代理收尾后父会话歇下") {
                rig.bridge.session(id: id)?.state == .settled && rig.bridge.session(id: id)?.subagents.first?.phase == .known(ends)
            }
        }
    }
}
#endif
