#if os(macOS)
import CueBridge
import CueStore
import Foundation
import Testing
@testable import CuePad

extension HistoryRulesTests {
    @Test func 出错后重试_对话只多出新的回答_会话歇下() async throws {
        let rig = try await Rig()
        defer { rig.shutdown() }
        let workspace = Workspace(services: rig.services)
        let id = try await rig.host.open(in: rig.cwd, launchToken: "retry", name: nil, model: nil, thinking: nil)
        let sessionID = try #require(rig.bridge.session(id: id)).sessionID
        let prompt = "跑一遍"
        rig.model.on(prompt, times: 1, .fail("fake model failure"))
        workspace.send(prompt, to: AgentTarget(session: sessionID))
        try await eventually("出错") { try await rig.records(.live).first?.state == .known(.error) }
        let failed = try #require(try await rig.records(.live).first)
        #expect(SessionRescue.of(failed, needsYou: false) == [.retry])
        try await eventually("对话里只有你的话") { try await rig.store.chatMessages(of: sessionID).map(\.text) == [prompt] }

        workspace.retry(failed)

        try await eventually("重跑做完") { try await rig.store.chatMessages(of: sessionID).map(\.text) == [prompt, "ECHO \(prompt)"] }
        try await eventually("歇下") { try await rig.records(.live).first?.state == .known(.settled) }
        #expect(try RawDB(rig.services.location.databaseURL).count("sendRecords") == 1)
    }
}
#endif
