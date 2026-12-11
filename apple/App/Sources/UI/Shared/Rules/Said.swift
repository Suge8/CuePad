import CueStore
import Foundation

nonisolated enum Said: Equatable, Sendable {
    case cue(CueMessage, host: String?)
    case request(DeliveryRequest)

    var id: UUID {
        switch self {
        case .cue(let message, _): message.id
        case .request(let request): request.id
        }
    }

    var content: String {
        switch self {
        case .cue(let message, _): message.text
        case .request(let request): request.content
        }
    }

    var at: Date {
        switch self {
        case .cue(let message, _): message.createdAt
        case .request(let request): request.createdAt
        }
    }

    var host: String? {
        switch self {
        case .cue(_, let host): host
        case .request(let request): request.hostID
        }
    }

    func trip(at moment: Speech.Moment) -> Speech.Trip {
        switch self {
        case .cue(let message, let host):
            Speech.trip(said: message.createdAt, delivered: message.deliveredAt, reachedServer: message.reachedServer, host: host, at: moment)
        case .request(let request): Speech.trip(request, at: moment)
        }
    }

    var roundTrip: Duration? {
        if case .request(let request) = self { request.roundTrip } else { nil }
    }

    var listener: Listener {
        switch self {
        case .cue: .cue
        case .request(let request): .session(request.target, host: request.hostID, mode: request.mode.known ?? .send, card: request.cardID)
        }
    }
}

nonisolated enum Listener: Equatable, Sendable {
    case cue
    case session(SendTarget, host: String, mode: DeliveryMode, card: UUID?)

    static func session(_ session: SessionState, mode: DeliveryMode, card: UUID? = nil) -> Listener {
        .session(SessionAddress(session), mode: mode, card: card)
    }

    static func session(_ address: SessionAddress, mode: DeliveryMode, card: UUID? = nil) -> Listener {
        .session(address.target, host: address.host, mode: mode, card: card)
    }
}

/// 往一个会话发东西要的全部：哪台 Mac、发给谁，与这家怎么认斜杠命令（`Slash.speaks`）。
nonisolated struct SessionAddress: Equatable {
    let host: String
    let target: SendTarget
    let agent: Open<AgentKind>

    init(_ session: SessionState) {
        host = session.hostID
        target = session.target
        agent = session.agent
    }
}
