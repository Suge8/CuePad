import CueStore
import SwiftUI

nonisolated struct SessionTaskLink: Sendable, Equatable {
    /// 只有会话的菜单写它，读它的也只有菜单（`SessionMenuItems.Linked`）：读到了、换了都不重算会话页
    @MainActor @Observable final class Watch { fileprivate(set) var now: SessionTaskLink? }

    /// 自成一层：绑定在哪造，哪就算读了它
    struct Reading: ViewModifier {
        let link: Watch
        let session: String?
        let project: UUID?
        @Environment(Workspace.self) private var workspace
        @Environment(AppServices.self) private var services

        private struct Key: Equatable {
            let session: String?
            let project: UUID?
        }

        func body(content: Content) -> some View {
            @Bindable var link = link
            content.observing(services.store, id: Key(session: session, project: project), into: $link.now, waits: true, onError: workspace.fail) { [session, project] store in
                try SessionTaskLink.read(sessionID: session ?? "", project: project, from: store)
            }
        }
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

