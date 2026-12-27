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

            func pending() async throws -> [ChatMessage.Tools.Item]? { try await runtime.checkpoint(of: sessionID)?.history.projectedRecap.pendingTools?.items }
            try await eventually("在跑的两步都读到") { try await pending()?.count == 2 }
            let running = try #require(try await pending())
            #expect(running.map(\.kind) == [.command, .command] && running.allSatisfy { $0.calls?.count == 1 }, "\(running)")
            let shown = try await details(running)
            #expect(shown.map { $0.output.contains("STEP-ONE") } == [true, false] && shown.map { $0.output.contains("STEP-TWO") } == [false, true], "\(shown)")
            #expect(shown.allSatisfy { $0.command?.contains("echo STEP-") == true }, "\(shown)")

            finishing.open()
            try await eventually("答完") { try await replies(store, sessionID).last?.contains("PROBED") == true && session(bridge)?.state == .settled }
            #expect(try await pending() == nil)
            let answered = try #require(try await store.chatMessages(of: sessionID).last { $0.role == .known(.pi) }?.tools?.items)
            #expect(answered.map(\.calls) == running.map(\.calls), "同一步在跑时与落成回答后是同样几次调用")
            #expect(try await details(answered) == shown)
        }
    }

    /// 会话一直开着，安静满 7 天，库里的对话清掉了：点开它，或又说一句，之前说的都补回来
    @Test func anOpenSessionWhoseConversationWasCleanedUpComesBackWhole() async throws {
        try await withOpenCode { sandbox, store, bridge, runtime in
            let id = try await runtime.open(in: sandbox.work, launchToken: "token-cleaned", name: nil, model: nil, thinking: nil)
            let sessionID = try #require(bridge.session(id: id)?.sessionID)
            try await bridge.send(SessionMessage(text: "Reply with exactly the word PONG and nothing else."), to: id)
            try await eventually("第一轮写进库") {
                try await replies(store, sessionID).last?.contains("PONG") == true && session(bridge)?.state == .settled
            }
            let said = try await store.chatMessages(of: sessionID).map(\.id)
            try await store.pruneMessages(olderThan: 7 * 86_400, now: .now + 8 * 86_400)
            #expect(try await store.chatMessages(of: sessionID).isEmpty)
            try await runtime.restoreTranscript(of: try #require(try await store.indexedSession(sessionID)))
            try await eventually("点开的补回来了") { try await store.chatMessages(of: sessionID).map(\.id) == said }

            try await store.pruneMessages(olderThan: 7 * 86_400, now: .now + 8 * 86_400)
            #expect(try await store.chatMessages(of: sessionID).isEmpty)
            try await bridge.send(SessionMessage(text: "Reply with exactly the word AGAIN."), to: id)
            try await eventually("第二轮写进库") { try await replies(store, sessionID).last?.contains("AGAIN") == true }
            #expect(try await store.chatMessages(of: sessionID).prefix(said.count).map(\.id) == said)
        }
    }
}
#endif
