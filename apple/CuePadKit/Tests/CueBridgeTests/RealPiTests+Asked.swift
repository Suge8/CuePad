#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

extension RealPiTests {
    /// 同伴问出的一轮歇下之后，别的扩展用自定义消息在歇着的会话里开一轮（同 FireCode 交回、定时提醒，`Fixtures/wake.ts`）：
    /// 这一轮不再算同伴那句，回到问之前那位（他那句）。中间没歇下就接着开的仍算同伴那句（`RealReviewAskTurnPiTests`）。
    @Test func 同伴那一段歇下之后_别的扩展开的一轮回到问之前那位() async throws {
        let pi = try await PiProcess(extraExtensions: ["wake.ts"])
        let bridge = Bridge(socketDirectory: pi.paths.socketDirectory)
        defer { bridge.stop(); pi.stop() }
        try bridge.start()
        try await eventually("桥发现真实 Pi 会话") { !bridge.sessions.isEmpty }
        let id = bridge.sessions[0].id
        func settled(by opener: UUID, after start: Date?) -> Bool {
            let session = bridge.session(id: id)
            return session?.state == .settled && session?.turnOpener?.delivery == opener && session?.turnStartedAt != start
        }

        let mine = UUID()
        try await bridge.send(SessionMessage(text: "他说的", deliveryID: mine.uuidString), to: id)
        try await eventually("他那一轮歇下") { settled(by: mine, after: nil) }
        let peer = UUID()
        try await bridge.send(SessionMessage(text: "同伴问的", deliveryID: peer.uuidString, policy: .peer(askedAt: .now)), to: id)
        try await eventually("同伴那一轮歇下、开轮的是它") { settled(by: peer, after: nil) }

        let before = bridge.session(id: id)?.turnStartedAt
        try Data().write(to: pi.paths.agentDirectory.appending(path: "wake"))
        try await eventually("那一轮歇下") { bridge.session(id: id)?.state == .settled && bridge.session(id: id)?.turnStartedAt != before }
        #expect(bridge.session(id: id)?.turnOpener?.delivery == mine, "别的扩展开的一轮：\(String(describing: bridge.session(id: id)?.turnOpener))")
    }
}
#endif
