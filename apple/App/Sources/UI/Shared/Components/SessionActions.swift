import CueStore
import SwiftUI

struct SessionActions: View {
    let session: SessionState
    var task: SessionTask?
    var ending = false
    @Environment(Workspace.self) private var workspace

    var body: some View {
        Group {
            Section {
                OpenSessionBeside(session: session)
                HandoffButton(session: session)
            }
            Section {
                if let task {
                    let item: CardMenu.Item = task.isPinned ? .unpin : .pin
                    Button(item.menuTitle, icon: item.icon) { workspace.setPinned(task.id, !task.isPinned) }
                }
                RowActionButtons(actions: [Self.rename(session, task: task, in: workspace)], place: .menu)
                MarkUnreadButton(session: session)
            }
            Section {
                if let later = Self.later(task, in: workspace) { RowActionButtons(actions: [later], place: .menu) }
                if let complete = Self.complete(session, task: task, in: workspace) { RowActionButtons(actions: [complete], place: .menu) }
                if let sleep = Self.sleep(session, task: task, ending: ending, in: workspace) { RowActionButtons(actions: [sleep], place: .menu) }
            }
        }
        .menuIcons()
    }

    private static func owned(_ task: SessionTask?) -> Bool { task?.isDone == false }

    static func rename(_ session: SessionState, task: SessionTask? = nil, in workspace: Workspace) -> RowAction {
        let ask = SessionAsk.rename(session, shown: TaskName(task, session: session.title).title)
        #if os(macOS)
        return RowAction("重命名…", menu: LocalizedStringResource("重命名…", table: "Menu"), icon: .rename) { workspace.sessionAsk = ask }
        #else
        return RowAction("重命名", menu: LocalizedStringResource("重命名", table: "Menu"), icon: .rename, tone: .quiet, enabled: workspace.services.syncing.reachesHost) { workspace.sessionAsk = ask }
        #endif
    }

    static func complete(_ session: SessionState, task: SessionTask?, in workspace: Workspace) -> RowAction? {
        guard session.canEnd || owned(task) else { return nil }
        let agent = SessionListItem(state: session, task: task)
        return RowAction(CardMenu.Item.complete.title, menu: CardMenu.Item.complete.menuTitle, icon: CardMenu.Item.complete.icon) { workspace.attempt { try await workspace.finish(agent) } }
    }

    /// 它那件事在等你时：放到稍后，或拿回来
    static func later(_ task: SessionTask?, in workspace: Workspace) -> RowAction? {
        guard let task, let held = workspace.held(task.id) else { return nil }
        let item: CardMenu.Item = held.later ? .ready : .later
        return RowAction(item.title, menu: item.menuTitle, icon: item.icon) { workspace.setLater(task.id, !held.later) }
    }

    static func sleep(_ session: SessionState, task: SessionTask? = nil, ending: Bool, recovering: Bool = false, in workspace: Workspace) -> RowAction? {
        guard recovering || session.canEnd && owned(task) else { return nil }
        return RowAction("休眠", menu: LocalizedStringResource("休眠", table: "Menu"), icon: .ended, enabled: !ending) { workspace.sleep(session) }
    }

    static func swipes(_ session: SessionState, task: SessionTask?, in workspace: Workspace) -> RowSwipes {
        RowSwipes(trailing: [complete(session, task: task, in: workspace), rename(session, task: task, in: workspace)].compactMap { $0 })
    }
}

struct MarkUnreadButton: View {
    let session: SessionState
    @Environment(AppServices.self) private var services
    @Environment(Workspace.self) private var workspace

    var body: some View {
        if session.canMarkUnread(services.sessionFeed.marks[session.sessionID], at: .now) {
            Button(LocalizedStringResource("标为未读", table: "Menu"), icon: .markUnread) { [store = services.store, id = session.sessionID] in workspace.attempt { try await store.mark(.sessionUnread(id)) } }
        }
    }
}

enum SessionAsk {
    case rename(SessionState, shown: String)
    case end(SessionState)
    case complete(CompletionAsk, claimer: UUID?, then: @MainActor (Workspace) async throws -> Void)
}
