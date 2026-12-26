#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

extension RealLiveAgentTests {
    /// 他点了名的那句话带着叫人的命令（`SessionBrief.calls`）：每一家照着运行都不问你，看号就认得出是哪条会话在叫，共用一个进程的 OpenCode 也认得出。
    @Test(arguments: RealAgents.kinds)
    func anAgentTheUserMentionedIsCalledWithTheTicketOfThatMessageWithoutAsking(_ agent: AgentKind) async throws {
        try RealAgents.require(agent)
        let library = try Fixture()
        let store = library.store
        let project = try await store.createProject(name: "Work", color: "blue").id
        try await store.recordMacAgents(host: "mac", name: nil, [MacAgent(kind: .codex, model: nil, models: [])])
        try await hosted(agent, store, library: library.directory, shellAsks: true) { bridge, model, _, open in
            let recorder = StateRecorder(store: store, hostID: "mac")
            _ = try await open()
            let session = try #require(bridge.session(id: try await open()))
            try await recorder.update(sessionID: session.sessionID, state: .settled, title: "caller", projectID: project, hosted: true)
            let said = try await store.requestDelivery("CALL-CHECK 让 @codex 看一遍", to: SendTarget(kind: .piSession, name: "", ref: session.sessionID), on: "mac")
            let brief = SessionBrief(cuepad: PiProcess.cuepad)
            // Pi、Claude Code 的测试台不把资料库交给会话里的命令，写在命令前面
            let place = [.pi, .claudeCode].contains(agent) ? "CUEPAD_LIBRARY_DIR='\(library.directory.path)' " : ""
            model.on({ !$0.tools.isEmpty && $0.prompt.contains("CALL-CHECK") }) { request in
                guard request.step == 0 else { return .say(request.results.last ?? "NO RESULT") }
                let ticket = request.prompt.firstMatch(of: /call ([0-9a-f\-]{36}) Codex/).map { String($0.output.1) } ?? "NO-TICKET"
                return Self.shell(agent, "\(place)\(brief.command) call \(ticket) Codex 'look at it'")
            }
            try await bridge.send(
                SessionMessage(text: said.content + "\n" + brief.calls([.codex], ticket: said.id), deliveryID: said.id.uuidString), to: session.id)
            var asked: [String] = []
            try await eventually("叫了 Codex") {
                if let question = bridge.session(id: session.id)?.question { asked.append(question.text) }
                let calls = try await store.deliveryRequests().filter { $0.launch?.agent == .codex }
                return !asked.isEmpty || !calls.isEmpty
            }
            #expect(asked.isEmpty, "\(asked)")
            let first = SessionName.display(name: nil, firstMessage: bridge.session(id: session.id)?.firstMessage)
            #expect(first == said.content, "没起名时会话名取的第一句")
            let call = try #require(try await store.deliveryRequests().first { $0.launch?.agent == .codex })
            #expect(call.caller == session.sessionID && call.launch?.prompt == "look at it")
        }
    }
}
#endif
