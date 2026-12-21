import CueStore
import Foundation

nonisolated struct SessionTaskLink: Sendable, Equatable {
    struct Key: Equatable {
        var session: String?
        var project: UUID?
    }

    var tasks: [LeafTask]
    var bindable: [LeafTask]
    /// 它做的那一步以前换下来的会话（`Card.formerSessionIDs`，不含它自己），最近的在前。
    var former: [SessionState] = []

    static func read(sessionID: String, project: UUID?, from store: isolated CueStore) throws -> SessionTaskLink {
        let tasks = try store.tasks(boundTo: sessionID)
        let former = Set(tasks.flatMap(\.task.formerSessionIDs)).subtracting([sessionID])
        return SessionTaskLink(
            tasks: tasks, bindable: try store.bindableTasks(in: project),
            former: try store.sessionItems(sessionIDs: Array(former)).values.map(\.state).sorted { ($0.stateSince, $0.sessionID) > ($1.stateSince, $1.sessionID) })
    }
}

