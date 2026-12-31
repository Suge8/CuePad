import CueStore
import Foundation

nonisolated struct LaunchProgress: Sendable, Equatable {
    var launch: UUID?
    var request: DeliveryRequest?
    var claimed: Claimed?
    var otherRequests: [DeliveryRequest] = []

    struct Claimed: Sendable, Equatable {
        var id: UUID
        var sessionID: String
    }

    enum Submission { case safe, waiting, confirm }

    enum Phase: Equatable {
        case idle
        /// `held`：还没离开这台，换一条不会开出两个
        case sending(DeliveryShown.Transit, held: Bool)
        case opening
        case unconfirmed(String)
        case failed(Speech.Failure)
        case missing
        case claimed

        /// 交出去了、还没有着落
        var inFlight: Bool {
            switch self {
            case .sending, .opening: true
            case .idle, .unconfirmed, .failed, .missing, .claimed: false
            }
        }

        var submission: Submission {
            switch self {
            case .idle, .failed: .safe
            case .sending(_, let held): held ? .safe : .waiting
            case .opening, .unconfirmed, .missing: .confirm
            case .claimed: .waiting
            }
        }
    }

    func submission(at moment: Speech.Moment) -> Submission {
        let current = phase(at: moment).submission
        return current == .waiting || otherRequests.isEmpty ? current : .confirm
    }

    func phase(at moment: Speech.Moment) -> Phase {
        if claimed != nil { return .claimed }
        guard let request else { return launch == nil ? .idle : .missing }
        let trip = Speech.trip(request, at: moment)
        switch trip {
        case .preparing: return .idle
        case .sending, .sent: return .sending(request.isWithdrawable ? .sending : .waking, held: request.isWithdrawable && trip == .sending)
        case .delivered: return .opening
        case .unconfirmed(let reason): return .unconfirmed(reason)
        case .failed(let failure): return .failed(failure)
        }
    }
}

nonisolated struct SessionLaunch: Equatable, Sendable {
    let request: UUID
    let token: String

    func progress(from store: isolated CueStore) throws -> LaunchProgress {
        let claimed = try store.sessionPage(SessionQuery(launchToken: token, limit: 1)).items.first
        let current = try store.deliveryRequest(request)
        let others = try current?.cardID.map { try store.unresolvedLaunches(for: $0).filter { $0.id != request } } ?? []
        return LaunchProgress(
            launch: request, request: current, claimed: claimed.map { .init(id: $0.id, sessionID: $0.state.sessionID) }, otherRequests: others)
    }
}
