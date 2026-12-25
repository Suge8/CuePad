import Foundation

/// 调试断中转（`-CuePadVoiceDropRelay`、`-CuePadRelayDown`、`-CuePadRelayPort`，`DebugRelayDrop`）伸进 `Relay` 的钩子；Release 里什么都不做。
extension DebugHooks {
    static func relayEndpoint(_ endpoint: URL) -> URL {
        #if DEBUG
        if args.relayPort > 0 { return URL(string: "ws://127.0.0.1:\(args.relayPort)/v1")! }
        return args.relayDown ? DebugRelayDrop.endpoint : endpoint
        #else
        endpoint
        #endif
    }

    static func relaySocket(_ socket: URLSessionWebSocketTask) {
        #if DEBUG
        DebugRelayDrop.socket = socket
        #endif
    }

    static func relayHold() async {
        #if DEBUG
        await DebugRelayDrop.hold()
        #endif
    }
}

#if DEBUG
enum DebugRelayDrop {
    /// discard 口：本机没人听，连上去立刻被拒（同中转的主机在、服务没起）
    static let endpoint = URL(string: "ws://127.0.0.1:9/v1")!
    static weak var socket: URLSessionWebSocketTask?
    private static var heldUntil: ContinuousClock.Instant?

    static func drop(for duration: Duration) {
        heldUntil = .now + duration
        socket?.cancel(with: .goingAway, reason: nil)
    }

    static func hold() async {
        guard let until = heldUntil else { return }
        try? await Task.sleep(until: until, clock: .continuous)
        heldUntil = nil
    }
}
#endif
