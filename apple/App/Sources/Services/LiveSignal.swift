import CueStore
import Foundation

nonisolated enum LiveSignal: Equatable, Codable, Sendable {
    case watch(request: UUID, session: String, open: Bool)
    /// `doorFailed`：手机要了入口（`watch` 的 `open`），Mac 开不了隧道口。旧版 Mac 不发这一项，所以是可选的。
    case pages(request: UUID, session: String, pages: [URL], serving: [URL], sent: Sent?, door: Door?, doorFailed: Bool? = nil)
    case show(request: UUID, session: String)
    case back(request: UUID, session: String)

    struct Sent: Equatable, Codable, Sendable {
        let url: URL
        let found: Bool
        let at: Date
    }

    struct Door: Equatable, Codable, Sendable {
        /// 手机连的那个口：它变了才重连。
        let entrance: Entrance
        /// 这个会话放行的端口：手机照搬到自己回环上的（`LiveTunnel.Proxy.mirror`），变了不断开正看着的页面。
        let ports: [Int]
    }

    struct Entrance: Equatable, Codable, Sendable {
        let addresses: [LiveTunnel.Address]
        let port: UInt16
        let ticket: Data
    }

    static let renewal = Duration.seconds(10)
    static let lease = Duration.seconds(30)

    var request: UUID {
        switch self {
        case .watch(let request, _, _), .pages(let request, _, _, _, _, _, _), .show(let request, _), .back(let request, _): request
        }
    }

    var answers: Bool { if case .pages = self { true } else { false } }
}
