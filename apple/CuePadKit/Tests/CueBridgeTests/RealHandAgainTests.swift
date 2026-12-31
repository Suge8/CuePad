#if os(macOS)
import CueStore
import CueTestSupport
import Darwin
import Foundation
import Testing
@testable import CueBridge

/// 对会话说的一句凭什么算读到了（`AgentKind.deliveryProof`），App 的 `DeliveryConfirmation` 靠它决定再不再交。各家的真 Agent。
@MainActor
@Suite(RealAgents.tiered, .enabled(if: Hosting.uncovered == nil || PinnedAgent.fullMatrix, Comment(rawValue: Hosting.uncovered ?? "")))
struct RealHandAgainTests {
    private func said(_ rig: EndRig, _ session: Session) throws -> [String] {
        try rig.record(session).messages.filter { $0.role == .known(.user) }.compactMap(\.deliveryID?.uuidString)
    }

    /// Cue 的话并进去、还没读到，进程就被杀了：会话记录里没有它；以同一个编号再交，会话里只有一句，模型只读到一次。
    @Test(arguments: [Hosting.claude, .codex, .dsh])
    func aMessageItNeverReadIsNotInItsRecordAndLandsOnceWhenHandedAgain(_ hosting: Hosting) async throws {
        try await EndRig.run(hosting, timing: noDeadline) { rig in
            let began = rig.work.appending(path: "began"), command = "touch began; sleep 60"
            let step: FakeReply = hosting == .codex ? .call("exec_command", ["cmd": command, "yield_time_ms": 60_000]) : RealLiveAgentTests.shell(hosting == .claude ? .claudeCode : .dsh, command)
            // 真模型说出一步至少要几百毫秒：Claude Code 攒约 100 毫秒才写会话文件，步骤开跑时那句早写下了
            rig.model.on({ !$0.tools.isEmpty && $0.prompt.contains("GO-ONE") }) { _ in Thread.sleep(forTimeInterval: 0.3); return step }
            let id = try await rig.open(), first = try #require(rig.bridge.session(id: id))
            let yours = SessionMessage(text: "GO-ONE", deliveryID: UUID().uuidString)
            let cue = SessionMessage(text: "CUE-TWO", deliveryID: UUID().uuidString, policy: .cue)
            try await rig.bridge.send(yours, to: id)
            try await eventually("在跑命令") {
                if let prompt = rig.bridge.session(id: id)?.question?.promptID { try await rig.bridge.answer(.confirmed(true), to: prompt, in: id) }
                return FileManager.default.fileExists(atPath: began.path)
            }
            try await rig.bridge.send(cue, to: id)
            kill(first.pid, SIGKILL)
            try await eventually("断了") { rig.bridge.session(id: id) == nil }
            await rig.runtime.released(first.sessionID, last: nil)
            #expect(try said(rig, first) == [yours.deliveryID], "没读到的，记录里不能有")
            #expect(!rig.asked("CUE-TWO"))

            rig.model.on({ !$0.tools.isEmpty && $0.prompt.contains("CUE-TWO") }) { _ in .say("GOT-IT") }
            let back = try await rig.runtime.resume(rig.indexed(first))
            try await rig.bridge.send(cue, to: back)
            try await eventually("答了、歇下") { rig.lastReply(first) == "GOT-IT" && rig.bridge.session(id: back)?.state == .settled }
            #expect(try said(rig, first) == [yours.deliveryID, cue.deliveryID])
            let read = try #require(rig.model.requests.last { !$0.tools.isEmpty })
            #expect(read.said.joined(separator: "\n").components(separatedBy: "CUE-TWO").count == 2, "模型读到了不止一次：\(read.said)")
        }
    }

    /// 上一次运行的 CuePad 起的进程还在：等它走了才算数、才接着
    @Test func theProcessAnEarlierCuePadLeftBehindIsGoneBeforeTheSessionIsPickedUp() async throws {
        try await EndRig.run(.codex, timing: noDeadline) { rig in
            let id = try await rig.open(), first = try await rig.converse("PING-ONE", in: id)
            let last = try #require(SessionProcess.running(pid: first.pid))
            let later = HostedProcesses(bridge: Bridge(socketDirectory: rig.work), timing: .system)
            await later.vacate(first.sessionID, last: last)
            #expect(!last.isRunning)
        }
    }

    /// Grok 答完一段才把你的话写全：开跑的那一刻凭它的摘要认
    @Test func grokSaysWhichMessageItIsRunningBeforeItsRecordHasIt() async throws {
        try await EndRig.run(.grok, timing: noDeadline) { rig in
            rig.hang("GO-ONE")
            let id = try await rig.open(), session = try #require(rig.bridge.session(id: id))
            let yours = SessionMessage(text: "GO-ONE", deliveryID: UUID().uuidString)
            try await rig.bridge.send(yours, to: id)
            try await eventually("在答") { rig.asked("GO-ONE") && FileManager.default.fileExists(atPath: session.sessionFile!.path) }
            #expect(rig.bridge.started.contains(UUID(uuidString: yours.deliveryID!)!), "问模型之前就报过在跑哪句")
            try await eventually("认得出在跑哪句") { try rig.record(session).transcript.running?.uuidString == yours.deliveryID }
        }
    }
}

extension RealOpenCodeTests {
    /// 收下就在它的库里：同一个编号再交只算一句，服务被杀了重开自己接着读
    @Test func aMessageHandedOverTwiceIsOneMessageAndSurvivesTheServiceDying() async throws {
        try await withOpenCode { sandbox, store, bridge, runtime in
            sandbox.model.on({ !$0.tools.isEmpty && $0.prompt.contains("GO-ONE") }) { _ in .stream(["Working on it"]) }
            sandbox.model.on({ !$0.tools.isEmpty && $0.prompt.contains("CUE-TWO") }) { _ in .say("GOT-IT") }
            let id = try await runtime.open(in: sandbox.work, launchToken: "t", name: nil, model: nil, thinking: nil)
            let sessionID = try #require(bridge.session(id: id)?.sessionID)
            try await bridge.send(SessionMessage(text: "GO-ONE", deliveryID: UUID().uuidString), to: id)
            try await eventually("在答") { sandbox.model.requests.contains { !$0.tools.isEmpty && $0.prompt.contains("GO-ONE") } }
            let cue = SessionMessage(text: "CUE-TWO", deliveryID: UUID().uuidString, policy: .cue)
            try await bridge.send(cue, to: id)
            let indexed = IndexedSession(id: sessionID, path: OpenCodeRuntime.path(sessionID), cwd: sandbox.work.path, lastActivityAt: .now, agent: .opencode)
            kill(try #require(sandbox.service?.pid), SIGKILL)
            try await eventually("断了") { bridge.session(id: id) == nil }
            let back = try await runtime.resume(indexed)
            try await bridge.send(cue, to: back)
            try await eventually("答了、歇下") {
                sandbox.model.requests.contains { !$0.tools.isEmpty && $0.prompt.contains("CUE-TWO") } && bridge.session(id: back)?.state == .settled
            }
            try await runtime.restoreTranscript(of: indexed)
            try await eventually("读进库") { try await replies(store, sessionID).last == "GOT-IT" }
            #expect(try await store.chatMessages(of: sessionID).filter { $0.role == .known(.user) }.map(\.text) == ["GO-ONE", "CUE-TWO"])
        }
    }
}
#endif
