#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

extension AskTests {
    /// 有一条没读回复的 target 被 asker 问过、答完。返回问之前他眼里的样子。
    func askedOnce(_ sessions: [String: FakeExtension], by asker: String = "asker", target: String = "target", answer: String = "在 /var/log") async throws {
        try await userTalks("问问 \(target)", to: asker)
        let asking = try agentRuns("ask", target, "日志放哪了？", "--wait", "60", "--json", in: asker)
        let before = sessions[target]?.messages.count ?? 0
        try await eventually("\(target) 收到这句") { (sessions[target]?.messages.count ?? 0) == before + 1 }
        try answers(answer, in: target)
        let reply = try await asking.json()
        #expect(reply["status"] as? String == "answered", "\(reply)")
        _ = try await eventually(services.store, { try $0.sessionState(target) }) { $0?.askedBy == asker && $0?.answered == true && $0?.lastReply == answer }
    }

    func unreadTarget() async throws -> [String: FakeExtension] {
        let sessions = try await hosted("asker", "asker2", "target")
        try await userTalks("看看日志", to: "target")
        try answers("日志没问题", in: "target")
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.state == .known(.settled) && $0?.answered == true }
        return sessions
    }

    /// 连着被两条会话问：第二次记下的仍是他眼里那一停（问之前那条没读的）。
    @Test func 审3_连着被两条会话问_没读的那条仍没读_到期不变() async throws {
        let sessions = try await unreadTarget()
        let before = try await looks("target")
        try await askedOnce(sessions)
        try await askedOnce(sessions, by: "asker2", answer: "还是 /var/log")
        let after = try await looks("target")
        #expect(after.status == .unread && after.unreadUntil == before.unreadUntil && after.tier == before.tier, "\(before) → \(after)")
    }

    /// 同伴那一轮还在跑时他打开看过：之后算读过。
    @Test func 审3_同伴那一轮还在跑时他看过_歇下后算读过() async throws {
        let sessions = try await unreadTarget()
        try await userTalks("问问 target", to: "asker")
        let asking = try agentRuns("ask", "target", "日志放哪了？", "--wait", "60", "--json", in: "asker")
        try await eventually("target 收到这句") { sessions["target"]?.messages.count == 2 }
        sessions["target"]?.setState(["kind": "thinking"])
        try await eventually("target 在跑") { try await services.store.sessionState("target")?.state.isWorking == true }
        try await userReads("target")
        try answers("在 /var/log", in: "target")
        _ = try await asking.json()
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.askedBy == "asker" && $0?.answered == true }
        #expect(try await looks("target").status == .idle)
    }

    func cueOnDuty() async throws {
        _ = try await services.store.updateCueProfile {
            $0.hostID = "mac-cue"
            $0.enabledAt = .now
        }
        try await services.store.recordMacPresence(host: "mac-cue") { true }
    }

    /// Cue 亲手留给他的那条，同伴那一轮还在跑时 Cue 又把别的会话留给他：问完那条仍留给他。
    @Test func 审3_Cue留给他的会话被问时_Cue又留了一条别的_问完那条仍留给他() async throws {
        try await cueOnDuty()
        let sessions = try await hosted("asker", "handed", "other")
        try await services.store.setTier(.push, of: "handed")
        try await services.store.setTier(.push, of: "other")
        for session in ["handed", "other"] {
            try await userTalks("你说说", to: session)
            try answers("说完了", in: session)
            _ = try await eventually(services.store, { try $0.sessionState(session) }) { $0?.state == .known(.settled) && $0?.answered == true }
        }
        try await services.store.leaveToYou("handed")
        _ = try await eventually(services.store, { try Set($0.sessionsAwaitingReply().map(\.sessionID)) }) { $0 == ["handed"] }

        try await userTalks("问问 handed", to: "asker")
        let asking = try agentRuns("ask", "handed", "你那边呢？", "--wait", "60", "--json", in: "asker")
        try await eventually("handed 收到") { sessions["handed"]?.messages.count == 2 }
        sessions["handed"]?.setState(["kind": "thinking"])
        try await eventually("handed 在跑") { try await services.store.sessionState("handed")?.state.isWorking == true }
        try await services.store.leaveToYou("other")
        try answers("好了", in: "handed")
        #expect(try await asking.json()["status"] as? String == "answered")
        _ = try await eventually(services.store, { try $0.sessionState("handed") }) { $0?.askedBy == "asker" && $0?.answered == true }
        let waiting = try await Set(services.store.sessionsAwaitingReply().map(\.sessionID)).subtracting(["asker"])
        #expect(waiting == ["handed", "other"], "Cue 留给他的那条丢了：\(waiting)")
    }

    /// "等你"里（Cue 面板、侧栏、看板的那一组）按他眼里那一停排：先停的在前，被问过不挪到最后。
    @Test func 审3_等你里先停的那条被问过_仍排在前面() async throws {
        try await cueOnDuty()
        let sessions = try await hosted("asker", "first", "second")
        for session in ["first", "second"] {
            try await userTalks("你说说", to: session)
            try answers("说完了", in: session)
            _ = try await eventually(services.store, { try $0.sessionState(session) }) { $0?.state == .known(.settled) && $0?.answered == true }
            try await Task.sleep(for: .milliseconds(20))
        }
        let order = try await eventually(services.store, { try $0.sessionsAwaitingReply().map(\.sessionID) }) { $0 == ["first", "second"] }
        try await askedOnce(sessions, target: "first")
        try answers("问完了", in: "asker")
        let after = try await eventually(services.store, { try $0.sessionsAwaitingReply().map(\.sessionID).filter { $0 != "asker" } }) { $0.count == 2 }
        #expect(after == order, "\(String(describing: order)) → \(String(describing: after))")
    }
}
#endif
