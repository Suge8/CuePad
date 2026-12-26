#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

extension RealLiveAgentTests {
    /// 在跑时提醒（`SessionLink.remind`）：手上那条命令照样跑完，同一轮里模型读到提醒；歇着时提醒不开一轮。对话里不摆出来。
    @Test(arguments: RealAgents.kinds)
    func aReminderReachesTheRunningTurnWithoutStoppingItAndNeverStartsOne(_ agent: AgentKind) async throws {
        try RealAgents.require(agent)
        let library = try Fixture()
        try await hosted(agent, library.store, library: library.directory) { bridge, model, work, open in
            let id = try await open()
            let command = "sleep 4; echo ONE > one.txt"
            let step: FakeReply = agent == .codex ? .call("exec_command", ["cmd": command, "yield_time_ms": 20_000]) : Self.shell(agent, command)
            let noted = { @Sendable (request: FakeRequest, mark: String) in String(decoding: request.body, as: UTF8.self).contains(mark) }
            model.on({ !$0.tools.isEmpty && noted($0, "LONG-TASK") }) { request in
                let ran = FileManager.default.fileExists(atPath: work.appending(path: "one.txt").path)
                return ran ? .say(noted(request, "NOTE-RUNNING") ? "SAW-NOTE" : "MISSED-NOTE") : step
            }
            let log = ChangeLog(bridge)
            try await bridge.send(SessionMessage(text: "LONG-TASK go"), to: id)
            @MainActor func working(until done: WorkState) async throws -> Bool {
                if let ask = bridge.session(id: id)?.question, let prompt = ask.promptID { try await bridge.answer(.confirmed(true), to: prompt, in: id) }
                return bridge.session(id: id)?.state == done
            }
            try await eventually("在跑命令") { try await working(until: .tool) }
            try await bridge.remind(AgentNote.mark + "NOTE-RUNNING", in: id)
            try await eventually("做完歇下") { try await working(until: .settled) && log.settles == 1 }
            #expect(FileManager.default.fileExists(atPath: work.appending(path: "one.txt").path), "命令没被打断")
            #expect(model.requests.contains { !$0.tools.isEmpty && noted($0, "NOTE-RUNNING") }, "同一轮里读到了提醒")

            let turns = { model.requests.filter { !$0.tools.isEmpty }.count }, before = turns()
            try? await bridge.remind(AgentNote.mark + "NOTE-IDLE", in: id)
            try await Task.sleep(for: .seconds(2))
            #expect(turns() == before && log.settles == 1 && bridge.session(id: id)?.state == .settled, "歇着时提醒开了一轮：\(log.states)")

            if let file = bridge.session(id: id)?.sessionFile {
                let read = try History.index(file: file, agent: agent, from: nil, files: library.store.files)
                #expect(read.messages.filter { $0.role == .known(.user) }.map(\.text) == ["LONG-TASK go"], "\(read.messages.map(\.text))")
                #expect(read.messages.last { $0.role == .known(.pi) }?.tools?.steps == 1, "这一轮的步骤没丢")
            }
        }
    }
}
#endif
