#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

extension RealLiveAgentTests {
    /// 过程展开时，在跑的那一步只由列表说，靠的是这家在跑时就列得出它（`AgentKind.listsRunningSteps`）；跑完的，哪家都带着用时
    @Test(arguments: RealAgents.kinds)
    func aRunningStepIsListedByTheAgentsThatClaimToAndEveryFinishedStepIsTimed(_ agent: AgentKind) async throws {
        try RealAgents.require(agent)
        let library = try Fixture()
        try await hosted(agent, library.store) { bridge, model, work, open in
            var mirror = SessionMirror(recorder: StateRecorder(store: library.store, hostID: "mac"))
            let changes = bridge.changes()
            let recording = Task { for await change in changes { _ = try? await mirror.apply(change) } }
            defer { recording.cancel() }
            let session = try #require(bridge.session(id: try await open()))
            @MainActor func steps() async throws -> (running: [ChatMessage.Tools.Item], answered: [ChatMessage.Tools.Item]) {
                if agent == .opencode {
                    let answer = try await library.store.chatMessages(of: session.sessionID).last { $0.role == .known(.pi) }
                    return (try await library.store.sessionState(session.sessionID)?.pendingTools?.items ?? [], answer?.tools?.items ?? [])
                }
                guard let file = bridge.session(id: session.id)?.sessionFile, FileManager.default.fileExists(atPath: file.path) else { return ([], []) }
                let read = try History.index(file: file, agent: agent, from: nil, transcript: true, files: library.store.files)
                return (read.checkpoint.projectedRecap.pendingTools?.items ?? [], read.messages.last { $0.role == .known(.pi) }?.tools?.items ?? [])
            }

            let done = work.appending(path: "done"), command = "while [ ! -e '\(done.path)' ]; do sleep 0.05; done"
            let run = agent == .codex ? FakeReply.call("exec_command", ["cmd": command]) : Self.shell(agent, command)
            model.on({ !$0.tools.isEmpty && $0.prompt.contains("STEP-CHECK") }) { $0.step == 0 ? run : .say("DONE") }
            /// Grok 跑这条命令前要批准
            @MainActor func state() async throws -> WorkState? {
                if let prompt = bridge.session(id: session.id)?.question?.promptID { try await bridge.answer(.confirmed(true), to: prompt, in: session.id) }
                return bridge.session(id: session.id)?.state
            }
            try await bridge.send(SessionMessage(text: "STEP-CHECK run it"), to: session.id)
            try await eventually("命令在跑") { try await state() == .tool }
            await quietPeriod(.seconds(1))
            if agent.listsRunningSteps {
                try await eventually("在跑的那一步列出来了") { try await steps().running.last?.runningSince != nil }
            } else {
                #expect(try await steps().running.allSatisfy { $0.runningSince == nil }, "\(agent.name) 在跑时已经列得出那一步：`listsRunningSteps` 该改了")
            }

            FileManager.default.createFile(atPath: done.path, contents: nil)
            try await eventually("答完") {
                let ended = try await state() == .settled, answered = try await steps().answered
                return ended && !answered.isEmpty
            }
            let answered = try await steps().answered
            #expect(answered.count == 1 && answered.allSatisfy { ($0.took ?? 0) > 0.5 && $0.runningSince == nil }, "\(answered)")
        }
    }
}
#endif
