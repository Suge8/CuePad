#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

extension AskTests {
    /// 歇下先报、回答晚于 5 秒才读进对话（机器很慢、会话文件很大）：--wait 等的是这一轮的回答，不该在 5 秒时报"没有回答"
    @Test func 审2_对方歇下后回答晚于5秒才读到_wait仍拿到回答() async throws {
        let sessions = try await hosted("asker", "target")
        try await userTalks("问问它", to: "asker")
        let asking = try agentRuns("ask", "target", "在吗？", "--wait", "40", "--json", in: "asker")
        let target = try #require(sessions["target"])
        try await eventually("对方收到") { target.messages.count == 1 }
        target.setState(["kind": "thinking"])
        try await eventually("对方开工") { try await services.store.sessionState("target")?.state.isWorking == true }
        target.setState(["kind": "idle"])
        try await eventually("对方歇下") { try await services.store.sessionState("target")?.state == .known(.settled) }
        try await Task.sleep(for: .seconds(7))
        try #require(rig.host.sessionFiles["target"]).reply("在，刚才在跑构建")
        let answer = try await asking.json()
        #expect(answer["status"] as? String == "answered" && answer["reply"] as? String == "在，刚才在跑构建", "\(answer)")
        let id = try #require(answer["id"] as? String)
        try await eventually("之后反复读，读到回答") {
            let later = try await agentRuns("ask", "--reply", id, "--json", in: "asker").json()
            return later["status"] as? String == "answered" && later["reply"] as? String == "在，刚才在跑构建"
        }
    }
    /// 同一台 Mac 上的会话，状态认不准（记录是上次开机留下的）：只许问本机之后，"认不准"这一条仍走得到
    @Test func 审2_本机上的会话状态认不准时_不问() async throws {
        try await hosted("asker")
        let project = try #require(try await services.store.sessionState("asker")?.projectID)
        #expect(try await services.store.sessionState("asker")?.hostID == TestApp.hostID)
        try await StateRecorder(store: services.store, hostID: TestApp.hostID, bootID: "上次开机").update(
            sessionID: "stale", state: .settled, title: "stale", projectID: project, hosted: true)
        try await userTalks("问问它", to: "asker")
        let asking = try await agentRuns("ask", "stale", "在吗？", in: "asker").result()
        #expect(asking.code == 1 && asking.err.contains("can't confirm"), "\(asking)")
    }
}
#endif
