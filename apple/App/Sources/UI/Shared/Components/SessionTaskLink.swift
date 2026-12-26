import CueStore
import Foundation

nonisolated struct SessionTaskLink: Sendable, Equatable {
    struct Key: Equatable {
        var session: String?
        var project: UUID?
    }

    /// 能并进去的任务。会话正做着一件有名的事时没有：挂到别的上面必然被拒（`CueStore.requireSessionFree`）。
    var bindable: [LeafTask]
    /// 它做的那一步以前换下来的会话（`Card.formerSessionIDs`，不含它自己），最近的在前。
    var former: [SessionState] = []

    static func read(sessionID: String, project: UUID?, from store: isolated CueStore) throws -> SessionTaskLink {
        let former = Set(try store.tasks(usedBy: sessionID).flatMap(\.task.formerSessionIDs)).subtracting([sessionID])
        return SessionTaskLink(
            bindable: try store.taskHolding(sessionID) == nil ? store.bindableTasks(in: project) : [],
            former: try store.sessionItems(sessionIDs: Array(former)).values.map(\.state).sorted { ($0.stateSince, $0.sessionID) > ($1.stateSince, $1.sessionID) })
    }
}

