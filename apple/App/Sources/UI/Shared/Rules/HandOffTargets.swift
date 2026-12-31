import CueStore
import Foundation

enum HandOffTargets {
    nonisolated struct Options: Equatable, Sendable {
        /// 不挑时交给哪条会话（`CueStore.handOffPlan`）：前面几步用过的那条，歇了的也算，交给它就醒；要新开一条的没有
        private(set) var planned: SessionListItem?
        /// 新会话开在哪台 Mac；没有能开的就是没有
        private(set) var host: String?
        /// 正在做别的有名任务的会话：挑了必然被拒
        let taken: Set<String>

        init(_ leaf: UUID, here: String?, in store: isolated CueStore) throws {
            taken = try store.sessionsTaken(besides: leaf)
            do {
                if case .session(let id, _, _) = try store.handOffPlan(leaf, host: here).destination { planned = try store.sessionItems(sessionIDs: [id])[id] }
                if case .launch(_, let host) = try store.handOffPlan(leaf, host: here, fresh: true).destination { self.host = host }
            } catch CueStoreError.noMac {}
        }
    }

    /// 能交给的会话：不挑时接着用的那条在最前，然后是本项目开着的，要他看的在前。
    static func sessions(_ live: [SessionListItem], project: UUID, options: Options, shown: (SessionListItem) -> SessionShown) -> [SessionListItem] {
        let open = live.filter { ($0.state.projectID ?? Project.defaultID) == project && !options.taken.contains($0.state.sessionID) && $0.id != options.planned?.id }
        return [options.planned].compactMap(\.self) + open.map { ($0, shown($0).urgency) }.sorted { $0.1 > $1.1 }.map(\.0)
    }
}
