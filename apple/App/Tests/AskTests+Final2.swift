#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

/// 审查 feat/ask @ 810625554：进程没了那一处的归还，发问方读到什么。
extension AskTests {
    private func askedAndStarted() async throws -> (target: FakeExtension, id: String) {
        let sessions = try await hosted("asker", "target")
        let target = try #require(sessions["target"])
        _ = try await userTalks("看看日志", to: "target")
        try answers("日志没问题", in: "target")
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.state == .known(.settled) && $0?.answered == true }
        try await userReads("target")
        try await userTalks("问问 target", to: "asker")
        let id = try #require(try await agentRuns("ask", "target", "日志放哪了？", "--json", in: "asker").json()["id"] as? String)
        try await eventually("target 收到这句") { target.messages.count == 2 }
        target.setState(["kind": "thinking"])
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.askedBy == "asker" && $0?.state.isWorking == true }
        return (target, id)
    }

    /// 它派的子代理在后台跑着：这一轮答完歇下，进程没了就记成被打断（离开了那一停）。
    private func subagentRuns(in target: FakeExtension) async throws {
        target.sendInfo(["subagents": [["name": "ui", "role": "工程师", "state": "running", "action": "Run $ swift test",
            "startedAt": FakeExtension.nowMillis, "settledAt": NSNull(), "model": NSNull()]]])
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.subagents.isEmpty == false }
    }

    /// 同伴那一段答完歇下时还有子代理在跑，之后进程没了（记成被打断）：那一停已是答完，发问方读到答完。
    @Test func 同伴那一段答完时子代理还在跑_之后进程没了_读到答完() async throws {
        let (target, id) = try await askedAndStarted()
        try await subagentRuns(in: target)
        try answers("在 /var/log", in: "target")
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.state == .known(.settled) && $0?.lastReply == "在 /var/log" }
        try await services.stateRecorder.exited(sessionID: "target", spoke: true)
        #expect(try await services.store.sessionState("target")?.state == .known(.interrupted))
        let read = try await agentRuns("ask", "--reply", id, "--json", in: "asker").json()
        #expect(read["status"] as? String == "answered" && read["reply"] as? String == "在 /var/log", "进程没了之后：\(read)")
    }

    /// 同伴那一段答完、歇着，托管的进程闲置退出（记录留着、仍歇着）：还在那一停里，发问方读到答完。
    @Test func 审6_同伴那一段答完后进程没了_读到答完() async throws {
        let (_, id) = try await askedAndStarted()
        try answers("在 /var/log", in: "target")
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.state == .known(.settled) && $0?.lastReply == "在 /var/log" }
        try await services.stateRecorder.exited(sessionID: "target", spoke: true)
        let after = try #require(try await services.store.sessionState("target"))
        let read = try await agentRuns("ask", "--reply", id, "--json", in: "asker").json()
        #expect(read["status"] as? String == "answered" && read["reply"] as? String == "在 /var/log", "进程没了之后：\(read)；会话 \(after.state)")
    }

    /// 同伴那一轮跑到一半进程没了（崩溃、被杀）：记成被打断，发问方读到被打断，不是答完、不是一直在跑。
    @Test func 审6_同伴那一轮跑到一半进程没了_读到被打断() async throws {
        let (_, id) = try await askedAndStarted()
        try #require(rig.host.sessionFiles["target"]).reply("我先看看")
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.lastReply == "我先看看" }
        try await services.stateRecorder.exited(sessionID: "target", spoke: true)
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.state == .known(.interrupted) }
        let read = try await agentRuns("ask", "--reply", id, "--json", in: "asker").json()
        #expect(read["status"] as? String == "interrupted", "进程没了之后：\(read)")
    }

    /// 开机对账（`launchMac`）发现被问的那条会话进程已不在：答完歇着的读到答完；跑到一半的记成被打断、读到被打断；
    /// 答完歇下时还有子代理在跑的，对账把它记成被打断（离开了那一停，这里得还），发问方仍读到答完。
    @Test(arguments: ["答完", "跑到一半", "答完时子代理还在跑"])
    func 开机时发现同伴问的那条会话进程已不在_读到它停在哪(how: String) async throws {
        let (target, id) = try await askedAndStarted()
        switch how {
        case "跑到一半":
            try #require(rig.host.sessionFiles["target"]).reply("我先看看")
            _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.lastReply == "我先看看" }
        default:
            if how == "答完时子代理还在跑" { try await subagentRuns(in: target) }
            try answers("在 /var/log", in: "target")
            _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.state == .known(.settled) && $0?.lastReply == "在 /var/log" }
        }
        let before = try #require(try await services.store.sessionState("target"))
        let gone = try shells.shell(of: "target").pid
        _ = try services.store.launchMac(host: TestApp.hostID, bootID: before.bootID, running: { $0.pid != gone })
        let after = try #require(try await services.store.sessionState("target"))
        #expect(after.state == .known(how == "答完" ? .settled : .interrupted))
        let read = try await agentRuns("ask", "--reply", id, "--json", in: "asker").json()
        let answered = how != "跑到一半"
        #expect(read["status"] as? String == (answered ? "answered" : "interrupted"), "开机对账之后：\(read)；会话 \(before.state) → \(after.state)")
        if answered { #expect(read["reply"] as? String == "在 /var/log") }
    }
}
#endif
