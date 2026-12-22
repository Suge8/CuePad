#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

/// 审查 review-sync ask 第四段：借用、归还与"问之前那一停"在边上说的话一致不一致。
extension AskTests {
    /// 他在会话页上点"压缩"（上下文快满时会话页给的那个按钮，`/compact` 斜杠命令，不换开轮者）：Pi 从歇着进压缩、压完回到歇着，
    /// 时刻接回压缩之前那一停（扩展的 beforeCompaction）。没开新的一轮。
    func compactsWhileSettled(_ ext: FakeExtension, _ session: String) async throws -> SessionState? {
        let before = try #require(try await services.store.sessionState(session))
        let since = Int((before.stateSince.timeIntervalSince1970 * 1000).rounded())
        ext.setState(["kind": "compacting"])
        try await eventually("\(session) 在压缩") { try await services.store.sessionState(session)?.state == .known(.compacting) }
        ext.setState(["kind": "idle", "since": since])
        return try await eventually(services.store, { try $0.sessionState(session) }) { $0?.state == .known(.settled) }
    }

    /// 他没读的那条被同伴问过、答完；他随后在它歇着时压缩了一次（没开新一轮）。接受的样子：压缩命令算他对它动过手，
    /// 借用随之还回去，开轮者回到他那句；他眼里那一停改按此刻这一停（同伴那一段的歇下），没读从这一停起算。
    @Test func 审4_同伴那一段歇下后压缩了一次_没开新一轮也还回去_那一停按此刻算() async throws {
        let sessions = try await unreadTarget()
        let mine = try #require(try await services.store.deliveryRequests(toSession: "target").first { $0.content == "看看日志" })
        try await askedOnce(sessions)
        let target = try #require(sessions["target"])
        let after = try #require(try await compactsWhileSettled(target, "target"))
        let shown = try await looks("target")
        #expect(after.askedBy == nil && after.turnOpener?.delivery == mine.id, "压缩完开轮者：\(String(describing: after.turnOpener))")
        #expect(shown.status == .unread && shown.unreadUntil == after.stateSince.addingTimeInterval(SessionState.unreadWindow), "\(shown)")
    }

    /// 同伴那一段歇下、还给问之前那位之后，Agent 自己又开了一轮（交回后台的活）。发问方之后再按请求号读（`--reply`）：
    /// 读到的仍只是同伴那一段的回答，不连着还回去之后那一轮说的。
    @Test func 审4_还回去之后Agent自己开的一轮_发问方再读回答_不连着那一轮说的() async throws {
        let sessions = try await hosted("asker", "target")
        _ = try await askedAfterYou(sessions)
        let asked = try #require(try await asks.last)
        let state = try await agentOwnTurn(in: "target", says: "后台的清理做完了")
        #expect(state?.askedBy == nil, "前提：已还回去")
        let later = try await agentRuns("ask", "--reply", String(asked.id.uuidString.prefix(8)), "--json", in: "asker").json()
        #expect(later["reply"] as? String == "在 /var/log", "\(later)")
    }
}
#endif
