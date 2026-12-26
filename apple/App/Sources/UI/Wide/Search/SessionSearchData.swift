import CueStore
import SwiftUI

nonisolated struct SessionSearchData: Sendable, Equatable {
    var live: [SessionState]
    var ended: [SessionState]
    var endedTotal: Int
    var talks: [String: SessionTalk]
    var undelivered: [String: Int]
    var tasks: [String: SessionTask]

    var total: Int { live.count + endedTotal }

    static func read(text: String, project: UUID?, endedLimit: Int, at moment: Speech.Moment, from store: isolated CueStore) throws -> SessionSearchData {
        let live = try store.sessionPage(SessionQuery(scope: .live, text: text, project: project, limit: .max, helpers: false))
        let ended = try store.sessionPage(SessionQuery(scope: .ended, text: text, project: project, limit: endedLimit, helpers: false))
        return SessionSearchData(
            live: live.items.map(\.listed), ended: ended.items.map(\.listed), endedTotal: ended.total,
            talks: Dictionary((live.items + ended.items).map { ($0.state.sessionID, $0.talk) }) { first, _ in first },
            undelivered: SessionListItem.undelivered(live.items + ended.items, at: moment),
            tasks: Dictionary((live.items + ended.items).compactMap { item in item.task.map { (item.state.sessionID, $0) } }) { first, _ in first })
    }
}
