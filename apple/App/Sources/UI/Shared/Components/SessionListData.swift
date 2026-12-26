import CueStore
import SwiftUI

nonisolated struct SessionListData: Sendable, Equatable {
    static let pageSize = 40

    struct Filter: Hashable, Sendable {
        var text: String
        var project: UUID?
    }

    struct Key: Equatable {
        var filter: Filter
        var limit: Int
        var moment: Speech.Moment
    }

    var filter: Filter
    var pinned: [SessionListItem]
    var now: [SessionListItem]
    var ended: [SessionListItem]
    var endedTotal: Int
    var ends: [UUID: Speech.Trip] = [:]

    var loaded: Int { ended.count }
    var hasMore: Bool { ended.count < endedTotal }
    var count: Int { pinned.count + now.count + endedTotal }
    var isEmpty: Bool { count == 0 }
    var showsPlace: Bool { filter.project == nil }

    static func read(
        text: String, project: UUID? = nil, historyLimit: Int, at moment: Speech.Moment, from store: isolated CueStore
    ) throws -> SessionListData {
        let pinned = try store.sessionPage(SessionQuery(scope: .all, text: text, project: project, pinned: true, limit: .max, helpers: false)).items
        let shown = Set(pinned.map(\.id))
        let live = try store.sessionPage(SessionQuery(scope: .current, text: text, project: project, limit: .max, helpers: false)).items
            .filter { !shown.contains($0.id) && $0.isCurrent(at: moment) }
        let marks = try store.sessionMarks(), cue = try store.cueDuty()
        let now = SessionState.inListOrder(live, state: \.state) { SessionShown($0.state, talk: $0.talk, marks: marks[$0.state.sessionID], cue: cue, at: moment) }
        // 置顶的、还在"现在"那段里的（已结束、正被叫醒）不在"更早"里再出现一次。
        let ended = try store.sessionPage(
            SessionQuery(scope: .ended, text: text, project: project, limit: historyLimit, excluding: pinned.map(\.id) + live.map(\.id), helpers: false))
        return SessionListData(
            filter: Filter(text: text, project: project), pinned: pinned, now: now,
            ended: ended.items, endedTotal: ended.total,
            ends: try (pinned.filter { $0.state.state != .known(.ended) } + live).reduce(into: [:]) { ends, item in
                ends[item.id] = MacDelivery.endProgress(try store.deliveryRequests(toSession: item.state.sessionID), at: moment)
            })
    }

}

extension SessionListData {
    var historyRuns: [TimeSection.Run<SessionListItem>] {
        TimeSection.split(ended, date: \.state.stateSince, now: .now)
    }
}
