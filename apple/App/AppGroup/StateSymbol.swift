import CueStore
import SwiftUI

/// 会话的每种状态画成哪个图形，App（`StateSign`）、小组件、实时活动同一份。
/// 小组件里没有 App 的资源目录，生成器照这里写的名字把符号另拷一份进它的 Symbols.xcassets（design/tools/cue-symbols.py），所以名字都要写全。
nonisolated enum StateSymbol: String, Sendable {
    case running = "session"
    case waiting = "waiting"
    case replied = "mail"
    case undelivered = "undelivered"
    case failure = "failure"
    case stop = "stop"
    case done = "done"
    case ended = "ended"
    case unknown = "unknown"
    case offline = "mac"

    var image: Image { Image(decorative: "cue.\(rawValue)") }
}

nonisolated extension SessionShown.Status {
    var symbol: StateSymbol {
        switch self {
        case .working, .cueAsking, .delivery(.preparing), .delivery(.inTransit), .delivery(.delivered): .running
        case .asking: .waiting
        case .unread, .awaitsReply: .replied
        case .delivery(.failed): .undelivered
        case .failed: .failure
        case .interrupted: .stop
        case .idle, .resting, .fresh: .done
        case .ended: .ended
        case .unknown: .unknown
        case .offline: .offline
        }
    }
}
