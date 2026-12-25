#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

extension RealOpenCodeTests {
    @Test func aStepOfTheRunningRoundKeepsItsCallsAndDetailOnceTheRoundIsAnswered() async throws {
        try await withOpenCode { sandbox, store, bridge, runtime in
            let finishing = sandbox.model.gate()
            sandbox.model.on(
                "Run the two probes",
                .call("shell", ["command": "echo STEP-ONE", "description": "First probe"]),
                .call("shell", ["command": "echo STEP-TWO", "description": "Second probe"]),
                .held(finishing, then: .say("PROBED")))
            let id = try await runtime.open(in: sandbox.work, launchToken: "token-steps", name: nil, model: nil, thinking: nil)
            let sessionID = try #require(bridge.session(id: id)?.sessionID)
            try await bridge.send(SessionMessage(text: "Run the two probes"), to: id)
            try await finishing.reached()
            let indexed = try #require(try await eventually(store, { try $0.indexedSessions().first { $0.id == sessionID } }) { $0 != nil })
            func details(_ steps: [ChatMessage.Tools.Item]) async throws -> [ToolCallDetail] {
                var found: [ToolCallDetail] = []
                for step in steps { found.append(try await runtime.stepDetail(try #require(step.calls), of: indexed)) }
                return found
            }

            let running = try #require(try await runtime.transcript(of: indexed, files: store.files).recap.pendingTools?.items)
            #expect(running.map(\.kind) == [.command, .command] && running.allSatisfy { $0.calls?.count == 1 }, "\(running)")
            let shown = try await details(running)
            #expect(shown.map { $0.output.contains("STEP-ONE") } == [true, false] && shown.map { $0.output.contains("STEP-TWO") } == [false, true], "\(shown)")
            #expect(shown.allSatisfy { $0.command?.contains("echo STEP-") == true }, "\(shown)")

            finishing.open()
            try await eventually("答完") { try await replies(store, sessionID).last?.contains("PROBED") == true && session(bridge)?.state == .settled }
            let read = try await runtime.transcript(of: indexed, files: store.files)
            #expect(read.recap.pendingTools == nil)
            let answered = try #require(read.messages.last { $0.role == .known(.pi) }?.tools?.items)
            #expect(answered.map(\.calls) == running.map(\.calls), "同一步在跑时与落成回答后是同样几次调用")
            #expect(try await details(answered) == shown)
        }
    }
}
#endif
