#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

extension RealCodexHostedTests {
    @Test func aStepOfTheRunningRoundKeepsItsCallsAndDetailOnceTheRoundIsAnswered() async throws {
        try await withCodexRig { rig in
            let finishing = rig.model.gate()
            rig.model.on("Run the two probes") { request in
                switch request.step {
                case 0: .call("exec_command", ["cmd": "echo STEP-ONE"])
                case 1: .call("exec_command", ["cmd": "echo STEP-TWO"])
                default: .held(finishing, then: .say("PROBED"))
                }
            }
            let id = try await open(rig, "token-steps")
            try await rig.bridge.send(SessionMessage(text: "Run the two probes."), to: id)
            try await finishing.reached()
            let session = try #require(rig.bridge.session(id: id))
            let indexed = IndexedSession(
                id: session.sessionID, path: try #require(session.sessionFile).path, cwd: rig.codex.work.path, lastActivityAt: .now, agent: .codex)
            func details(_ steps: [ChatMessage.Tools.Item]) async throws -> [ToolCallDetail] {
                var found: [ToolCallDetail] = []
                for step in steps { found.append(try await rig.runtime.stepDetail(try #require(step.calls), of: indexed)) }
                return found
            }

            let running = try #require(try rig.transcript(session).recap.pendingTools?.items)
            #expect(running.map(\.kind) == [.command, .command] && running.allSatisfy { $0.calls?.count == 1 }, "\(running)")
            let shown = try await details(running)
            #expect(shown.map { $0.output.contains("STEP-ONE") } == [true, false] && shown.map { $0.output.contains("STEP-TWO") } == [false, true], "\(shown)")
            #expect(shown.allSatisfy { $0.command?.contains("echo STEP-") == true }, "\(shown)")

            finishing.open()
            try await eventually("答完") { rig.bridge.session(id: id).map { $0.state == .settled && rig.replies($0).last == "PROBED" } == true }
            let read = try rig.transcript(session)
            #expect(read.recap.pendingTools == nil)
            let answered = try #require(read.messages.last { $0.role == .known(.pi) }?.tools?.items)
            #expect(answered.map(\.calls) == running.map(\.calls), "同一步在跑时与落成回答后是同样几次调用")
            #expect(try await details(answered) == shown)
        }
    }
}
#endif
