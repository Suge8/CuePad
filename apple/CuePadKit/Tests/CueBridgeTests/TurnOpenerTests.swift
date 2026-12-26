#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

/// 这一轮是谁开的（`Session.turnOpener`）：Agent 接着做开头那句交的事时自己开的一轮（子代理交回、后台命令做完、CuePad 补的重做），
/// 中间没歇下就仍是开头那句；App 重开接上一轮在跑的，不改开轮者。

@MainActor
@Suite(RealAgents.needs(.pi), RealAgents.tiered)
struct RealTurnOpenerPiTests {
    /// Cue 或叫它来的会话开的一轮派了子代理、歇下等它；子代理交回时 FireCode 在歇着的指挥官里开一轮（before_agent_start 的 custom）。
    /// 这一轮是在做开头那句交的事：开轮者仍是那句（叫它来的：歇下不推、不算新回复；Cue 的：Cue 照样能插话）。
    @Test(arguments: [false, true]) func 派了子代理的一轮_交回开的一轮仍归开头那句(_ byCaller: Bool) async throws {
        let pi = try await PiProcess(extraExtensions: [], firecode: true)
        let bridge = Bridge(socketDirectory: pi.paths.socketDirectory)
        defer { bridge.stop(); pi.stop() }
        try bridge.start()
        try await eventually("桥发现指挥官会话") { !bridge.sessions.isEmpty }
        let id = bridge.sessions[0].id
        pi.model.on("派个子代理", .call("subagents", ["action": "start", "worker": "ui", "role": "工程师", "prompt": "子任务"]), .say("TOOL_DONE"))
        let worker = pi.model.gate(), handback = pi.model.gate()
        pi.model.on({ $0.prompt == "子任务" }) { _ in .held(worker, then: .say("子任务做完")) }
        pi.model.on({ $0.prompt.contains("firecode_master_event") }) { _ in .held(handback, then: .say("收到交回")) }

        let first = TurnOpener(delivery: UUID(), cue: !byCaller)
        try await bridge.send(
            SessionMessage(text: "派个子代理", deliveryID: first.delivery.uuidString, policy: byCaller ? .caller : .cue), to: id)
        try await eventually("指挥官歇下、等子代理") {
            recap(of: bridge.session(id: id))?.lastReply == "TOOL_DONE" && bridge.session(id: id)?.state == .delegating || pi.subagentsToolFailed
        }
        try pi.requireSubagentsTool()
        #expect(bridge.session(id: id)?.turnOpener == first)

        worker.openForever()
        try await handback.reached()
        #expect(bridge.session(id: id)?.turnOpener == first, "子代理交回开的一轮成了他开的：\(String(describing: bridge.session(id: id)?.turnOpener))")
        if !byCaller {
            var refused: (any Error)?
            do { try await bridge.send(SessionMessage(text: "顺便把测试补上", deliveryID: UUID().uuidString, policy: .cue), to: id) } catch { refused = error }
            #expect(refused == nil, "Cue 对自己交的事插话被拒：\(String(describing: refused))")
            return
        }
        handback.openForever()
        try await eventually("全部歇下") { bridge.session(id: id)?.state == .settled }
        #expect(bridge.session(id: id)?.turnOpener == first, "叫它来的那一轮做完时开轮者：\(String(describing: bridge.session(id: id)?.turnOpener))")
    }
}

@MainActor
@Suite(RealAgents.needs(.claudeCode), RealAgents.tiered)
struct RealTurnOpenerClaudeTests {
    /// 网关不跑 auto 的安全检查：Cue 开的一轮头一回被拒，CuePad 补一句不显示的话叫它重做（`askEachStep`）。重做的这一步仍是 Cue 开的那一轮。
    @Test func Cue开的一轮被拒后CuePad补话重做_仍是Cue开的() async throws {
        try await ClaudeTestbed.run { testbed in
            try testbed.startConnected()
            let id = try await testbed.runtime.open(in: testbed.work, launchToken: "t", name: nil, model: nil, thinking: nil)
            let touched = testbed.work.appending(path: "gateway.txt")
            let touch = FakeReply.call("Bash", ["command": #"python3 -c "open('\#(touched.path)', 'w')""#, "description": "touch"])
            testbed.on("GATEWAY") { $0.step == 0 ? touch : .say("DONE") }

            let cue = TurnOpener(delivery: UUID(), cue: true)
            try await testbed.bridge.send(SessionMessage(text: "GATEWAY touch it", deliveryID: cue.delivery.uuidString, policy: .cue), to: id)
            try await eventually("被拒后换成逐条问，重做那一步时问你") { testbed.bridge.session(id: id)?.question != nil }
            #expect(testbed.bridge.session(id: id)?.turnOpener == cue, "CuePad 补话重做的一步成了他开的：\(String(describing: testbed.bridge.session(id: id)?.turnOpener))")
        }
    }

    /// 12-27：Claude Code 对每条斜杠命令都报开始与收尾，/context、/compact 自己就办完：都算开轮的话，压缩一下就重开了做完的事。
    @Test func 斜杠命令让模型干了活才算它开的轮_派给子代理的也算_自己就办完的不算() async throws {
        try await ClaudeTestbed.run { testbed in
            func write(_ path: String, _ text: String) throws {
                let file = testbed.work.appending(path: path)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try text.write(to: file, atomically: true, encoding: .utf8)
            }
            try write(".claude/commands/greet.md", "Say TEMPLATE please\n")
            try write(".claude/skills/forked/SKILL.md", "---\nname: forked\ndescription: Work in a fork\ncontext: fork\n---\nFORKED-WORK now\n")
            try testbed.startConnected()
            let id = try await testbed.runtime.open(in: testbed.work, launchToken: "t", name: nil, model: nil, thinking: nil)
            testbed.on("CHAT", .say("OK " + String(repeating: "长长的回答 ", count: 400)))
            testbed.on("TEMPLATE", .say("HELLO"))
            let forked = testbed.model.gate()
            testbed.on("FORKED-WORK", .held(forked, then: .say("FORK-DONE")))
            var last = TurnOpener(delivery: UUID(), cue: false)
            for _ in 1...2 {
                let after = Date()
                last = TurnOpener(delivery: UUID(), cue: false)
                try await testbed.bridge.send(SessionMessage(text: "CHAT " + String(repeating: "填充 ", count: 800), deliveryID: last.delivery.uuidString), to: id)
                try await testbed.waitForTurn(id, since: after)
            }
            for (line, opens) in [("/context", false), ("/compact", false), ("/greet", true), ("/context", false), ("/forked", true)] {
                let opener = TurnOpener(delivery: UUID(), cue: false)
                try await testbed.bridge.command(line, opener: opener, in: id)
                if line == "/forked" {
                    #expect(testbed.bridge.session(id: id)?.turnOpener == opener, "子代理还在做，命令已经算收下、算开了这一轮")
                    forked.openForever()
                }
                try await eventually("\(line) 办完歇下") { testbed.bridge.session(id: id)?.state == .settled }
                if opens { last = opener }
                #expect(testbed.bridge.session(id: id)?.turnOpener == last, "\(line)")
            }
        }
    }

    /// 叫它来的那一轮派了子代理与后台命令、先答一句歇着等；它们做完时 Claude Code 自己接着开的一轮（`task_notification`、`owedSince`）仍是那句开的。
    @Test func 叫它来的那一轮派了后台的活_做完接着开的一轮仍是那句() async throws {
        try await ClaudeTestbed.run(settings: ClaudeTestbed.backgroundSettings) { testbed in
            try testbed.startConnected()
            let id = try await testbed.runtime.open(in: testbed.work, launchToken: "t", name: nil, model: nil, thinking: nil)
            testbed.playBackgroundWork()
            let call = TurnOpener(delivery: UUID(), cue: false)
            try await testbed.bridge.send(
                SessionMessage(text: ClaudeTestbed.backgroundWork, deliveryID: call.delivery.uuidString, policy: .caller), to: id)
            try await testbed.finishBackgroundWork(id)
            #expect(testbed.bridge.session(id: id)?.turnOpener == call, "子代理交回后接着的一轮：\(String(describing: testbed.bridge.session(id: id)?.turnOpener))")
            try await eventually("后台命令做完、全部歇下") {
                testbed.bridge.session(id: id)?.state == .settled
                    && (try? testbed.transcript(testbed.bridge.session(id: id)?.sessionFile))?.recap.lastReply?.contains("BG_DONE") == true
            }
            #expect(testbed.bridge.session(id: id)?.turnOpener == call, "后台命令做完接着的一轮：\(String(describing: testbed.bridge.session(id: id)?.turnOpener))")
        }
    }
}

@MainActor
@Suite(RealAgents.needs(.opencode), RealAgents.tiered, .timeLimit(.minutes(10)))
struct RealTurnOpenerOpenCodeTests {
    func session(_ bridge: Bridge) -> Session? { bridge.sessions.first { $0.agent == .opencode } }

    /// 他自己起的 OpenCode 服务（托管的会话活过 App）：叫它来的那一轮还在跑时 App 重开，接上这一轮不改库里的开轮者（`servesCaller` 由它来）。
    @Test func App重开时叫它来的那一轮还在跑_接上后开轮者不变() async throws {
        try await RealOpenCodeTests().withOpenCode { sandbox, store, bridge, runtime in
            var mirror = SessionMirror(recorder: StateRecorder(store: store, hostID: "mac"))
            let changes = bridge.changes()
            let recording = Task { for await change in changes { _ = try? await mirror.apply(change) } }
            defer { recording.cancel() }
            try await sandbox.run(["service", "start"])
            let gate = sandbox.model.gate()
            sandbox.model.on("HOLD-ON", .held(gate, then: .say("HELD-DONE")))
            let id = try await runtime.open(in: sandbox.work, launchToken: "t-call", name: nil, model: nil, thinking: nil)
            let hosted = try #require(bridge.session(id: id)?.sessionID)
            let call = TurnOpener(delivery: UUID(), cue: false)
            try await bridge.send(SessionMessage(text: "HOLD-ON please", deliveryID: call.delivery.uuidString, policy: .caller), to: id)
            try await gate.reached()
            try await eventually("这一轮写进库") { try await store.sessionState(hosted)?.turnOpener == call }

            await runtime.stop()()
            let reconnected = sandbox.runtime(bridge, store)
            try reconnected.start()
            try await eventually("重新接上、这一轮仍在跑") { session(bridge)?.state.hasPendingWork == true }
            await quietPeriod(.seconds(2))
            let stored = try await store.sessionState(hosted)?.turnOpener
            #expect(stored == call, "App 重开接上在跑的一轮，库里的开轮者成了 \(String(describing: stored))")
            gate.openForever()
            try await eventually("答完") { session(bridge)?.state == .settled }
            await reconnected.stop()()
            try await sandbox.run(["service", "stop"])
        }
    }

    /// 他在 OpenCode 的别的客户端说的一句（不经 CuePad，进收件箱时不带投送标识）：会话从这一句起是他的、换一个新的轮号。
    /// CuePad 自己发的斜杠命令进收件箱时同样不带标识（命令接口不收 metadata），不算：开轮者是这条命令的。
    @Test func 别的客户端说的一句算他的_CuePad的斜杠命令不算() async throws {
        try await RealOpenCodeTests().withOpenCode { sandbox, _, bridge, runtime in
            let id = try await runtime.open(in: sandbox.work, launchToken: "t-else", name: nil, model: nil, thinking: nil)
            @MainActor func settled(after start: Date?) -> Bool {
                guard let live = bridge.session(id: id) else { return false }
                return live.state == .settled && live.turnStartedAt != nil && live.turnStartedAt != start
            }
            let call = TurnOpener(delivery: UUID(), cue: false)
            try await bridge.send(SessionMessage(text: "Reply with exactly CALL.", deliveryID: call.delivery.uuidString, policy: .caller), to: id)
            try await eventually("叫它来的那一轮歇下") { settled(after: nil) && bridge.session(id: id)?.turnOpener == call }

            let cue = TurnOpener(delivery: UUID(), cue: true)
            var start = bridge.session(id: id)?.turnStartedAt
            try await bridge.command("/review", opener: cue, in: id)
            try await eventually("Cue 的斜杠命令那一轮歇下") { settled(after: start) }
            #expect(bridge.session(id: id)?.turnOpener == cue, "CuePad 的斜杠命令开的一轮：\(String(describing: bridge.session(id: id)?.turnOpener))")

            start = bridge.session(id: id)?.turnStartedAt
            let sessionID = try #require(bridge.session(id: id)?.sessionID)
            _ = try await sandbox.api("POST", "/api/session/\(sessionID)/prompt", ["text": "Reply with exactly OTHER."])
            try await eventually("别的客户端那一轮歇下") { settled(after: start) }
            let opener = bridge.session(id: id)?.turnOpener
            #expect(opener != nil && opener?.cue == false && opener != call && opener != cue, "别的客户端说的一句：\(String(describing: opener))")
        }
    }
}
#endif
