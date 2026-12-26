#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

/// 审查 review-sync ask 进主干前：合并主干之后的读法与读回截止。
extension AskTests {
    /// 主干的新版式：一件事一张等你的卡，几条会话各一块（`TaskBoard.Held.asks`）。同一件任务下两条会话都留给他，先停的那条被同伴问过、答完：
    /// 卡里仍是它在前，卡上等了多久仍从它问之前那一停算；"等你"的先后不变。
    @Test func 审5_同一件任务下两条会话_先停的那条被同伴问过_等你卡仍以它为首_等了多久按问之前() async throws {
        try await cueOnDuty()
        let sessions = try await hosted("asker", "first", "second")
        let project = try #require(try await services.store.sessionState("first")?.projectID)
        let task = try await services.store.createTask("修登录页", in: project)
        let one = try await services.store.createTask("先复现", under: task.id)
        let two = try await services.store.createTask("再修", under: task.id)
        try await services.store.bindSession("first", to: one.id)
        try await services.store.bindSession("second", to: two.id)
        var stops: [String: Date] = [:]
        for session in ["first", "second"] {
            try await services.store.setTier(.push, of: session)
            try await userTalks("你说说", to: session)
            try answers("说完了", in: session)
            stops[session] = try await eventually(services.store, { try $0.sessionState(session) }) {
                $0?.state == .known(.settled) && $0?.answered == true
            }?.stateSince
            try await services.store.leaveToYou(session)
            try await Task.sleep(for: .milliseconds(20))
        }
        func card() async throws -> TaskBoard.Held? { try await TaskBoard.read(from: services.store).held.first { $0.item.task.id == task.id } }
        let before = try #require(try await card())
        #expect(before.asks.map(\.id) == ["first", "second"] && before.session.yourStop.since == stops["first"],
                "前提：\(before.asks.map(\.id)) \(before.session.yourStop.since)")

        try await askedOnce(sessions, target: "first")
        try answers("问完了", in: "asker")
        _ = try await eventually(services.store, { try $0.sessionState("asker") }) { $0?.state == .known(.settled) }
        let after = try #require(try await card())
        #expect(after.asks.map(\.id) == ["first", "second"], "被问过的那条挪到了后面：\(after.asks.map(\.id))")
        #expect(after.session.yourStop.since == stops["first"], "卡上等了多久改从 \(after.session.yourStop.since) 算，问之前是 \(String(describing: stops["first"]))")
        let waiting = try await services.store.sessionsAwaitingReply().map(\.sessionID).filter { $0 != "asker" }
        #expect(waiting == ["first", "second"], "\(waiting)")
    }
}
#endif
