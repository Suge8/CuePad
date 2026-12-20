import CueStore
import Foundation

enum HandOffTargets {
    nonisolated struct Options: Equatable, Sendable {
        var plan: HandOffPlan?
        var bound: SessionListItem?
        var fresh: HandOffPlan?
        var opening: String?
        var taken: Set<String> = []
        var noMac = false

        init(_ card: UUID?, in store: isolated CueStore) throws {
            guard let card else { return }
            taken = try store.sessionsTaken(besides: card)
            let plan: HandOffPlan
            do {
                plan = try store.handOffPlan(card, host: nil)
            } catch CueStoreError.noMac {
                noMac = true
                return
            }
            self.plan = plan
            opening = try store.opening(of: plan.leaf, true)
            guard case .session(let id, _, _) = plan.destination else { fresh = plan; return }
            bound = try store.sessionItems(sessionIDs: [id])[id]
            fresh = try store.handOffPlan(card, host: nil, fresh: true)
        }
    }

    /// 能交给的开着的会话：去掉正在做别的有名任务的（`taken`），选了必然被拒。
    static func sessions(
        _ live: [SessionListItem], project: UUID?, bound: SessionListItem? = nil, taken: Set<String> = [], at moment: Speech.Moment
    ) -> [SessionListItem] {
        func key(_ item: SessionListItem) -> (Int, Int) {
            (item.state.projectID == project && project != nil ? 1 : 0, SessionShown(item.state, delivery: item.delivery, at: moment).urgency)
        }
        let sorted = live.filter { !taken.contains($0.state.sessionID) }.sorted { key($0) > key($1) }
        guard let bound, !sorted.contains(where: { $0.state.sessionID == bound.state.sessionID }) else { return sorted }
        return [bound] + sorted
    }

    static func title(_ item: SessionListItem, project: Project?, shown: SessionShown, at moment: Speech.Moment) -> Dotted {
        Dotted(item.name(at: moment).title, item.state.agentMark, SessionPlace.name(of: item.state, project: project), shown.label)
    }
}
