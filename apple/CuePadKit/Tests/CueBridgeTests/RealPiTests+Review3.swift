#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

extension RealPiTests {
    /// 同伴的话开的一轮歇下后，他在 Pi 的终端里打一句开新的一轮：这一轮不是同伴那句开的。
    @Test func 审3_同伴的话开的一轮之后_他在终端里开的一轮_开轮的不再是同伴那句() async throws {
        try await withRig { pi, bridge, s in
            let peer = UUID()
            try await bridge.send(SessionMessage(text: "同伴问的", deliveryID: peer.uuidString, policy: .peer(askedAt: .now)), to: s.id)
            try await eventually("同伴那一轮歇下、由它开") {
                bridge.sessions.first?.state == .settled && bridge.sessions.first?.turnOpener?.delivery == peer
            }
            let before = bridge.sessions.first?.turnStartedAt
            try pi.prompt("他在终端里开的一轮")
            _ = try await pi.waitForEvent("他那一轮结束") { $0["type"] as? String == "agent_end" }
            try await eventually("他那一轮歇下") {
                bridge.sessions.first?.state == .settled && bridge.sessions.first?.turnStartedAt != before
            }
            #expect(bridge.sessions.first?.turnOpener?.delivery != peer, "他在终端里开的一轮仍记成同伴那句开的")
        }
    }
}
#endif
