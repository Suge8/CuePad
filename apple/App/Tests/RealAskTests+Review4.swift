#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

extension RealAskTests {
    /// 送达前核对"问了之后又开过一轮"比的是桥手里这一轮的开始时刻；真 Pi 每一次模型请求（turn_start）都换它。
    /// b 上一轮请求了三次模型（两次跑工具、一次说话）、歇下；之后 a 问 b：照常交出、读到回答，不因为那一轮里的几次请求被当成"又开过一轮"。
    @Test func 审4_被问的会话上一轮请求了几次模型_歇下后问它_照常交出() async throws {
        let rig = try await HistoryRulesTests.Rig()
        defer { rig.shutdown() }
        let project = try await rig.store.createProject(name: "Work", color: "blue")
        try await rig.store.setDirectory(rig.cwd.path, for: project.id)
        let a = try #require(rig.bridge.session(id: try await rig.host.open(in: rig.cwd, launchToken: "ask-a", name: nil, model: nil, thinking: nil))).sessionID
        let b = try #require(rig.bridge.session(id: try await rig.host.open(in: rig.cwd, launchToken: "ask-b", name: nil, model: nil, thinking: nil))).sessionID
        for id in [a, b] {
            try await eventually("\(id) 进了这个项目") { try await rig.store.sessionState(id)?.projectID == project.id }
        }
        let cuepad = "'\(Bundle.main.bundleURL.appending(path: "Contents/Helpers/cuepad").path)'"
        let library = "'\(rig.services.location.directory.path)'"
        rig.model.on("HELLO-B", .call("bash", ["command": "sleep 0.4"]), .call("bash", ["command": "sleep 0.4"]), .say("HI-B"))
        rig.model.on("ASK-B") { request in
            request.step == 0
                ? .call("bash", ["command": "CUEPAD_LIBRARY_DIR=\(library) \(cuepad) ask \(b) PEER-QUESTION --wait 120 --json"])
                : .say(request.results.last ?? "NO RESULT")
        }
        rig.model.on("PEER-QUESTION", .say("PEER-ANSWER"))

        let sent = Date()
        Workspace(services: rig.services).send("HELLO-B", to: AgentTarget(session: b))
        let settled = try #require(try await eventually(rig.store, { try $0.sessionState(b) }) {
            $0?.state == .known(.settled) && $0?.lastReply == "HI-B" && $0?.answered == true
        })
        let steps = rig.model.requests.filter { $0.prompt.contains("HELLO-B") && !$0.isTitle }.count
        let turnStart = rig.bridge.sessions.first { $0.sessionID == b }?.turnStartedAt ?? .distantPast
        #expect(steps >= 3 && turnStart.timeIntervalSince(sent) > 0.6, "前提：那一轮请求了 \(steps) 次模型，桥手里的开始时刻在发话后 \(turnStart.timeIntervalSince(sent)) 秒")

        Workspace(services: rig.services).send("ASK-B", to: AgentTarget(session: a))
        try await eventually("a 这一轮读到 b 的回答或被拒") {
            let last = try await rig.replies(of: a).last ?? ""
            return last.contains("PEER-ANSWER") || last.contains("status")
        }
        let read = try #require(rig.model.requests.last { $0.prompt.contains("ASK-B") && $0.step == 1 }?.results.last)
        #expect(read.contains("\"answered\"") && read.contains("PEER-ANSWER"), "b 上一轮歇于 \(settled.stateSince)，开始时刻 \(turnStart)：\(read)")
    }
}
#endif
