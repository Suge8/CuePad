#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

/// 审查 review-sync ask 第四段：借用、归还与"问之前那一停"在边上说的话一致不一致。
extension AskTests {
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
