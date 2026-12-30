import CueStore
import SwiftUI

/// 会话页标题的菜单：这条会话叫什么、归哪件事、在哪个文件夹里干活。行上的菜单（`SessionActions`）管这一行：并排、置顶、完成、休眠。
struct SessionMenuItems: View {
    let session: SessionState
    let place: String?
    let task: SessionTaskLink?
    let pin: SessionTask?
    /// 手机的页头没有换档的钮，档在这张菜单里换；宽屏在胶囊里（`CueTierButton`），不给。
    var tier: CueTier?
    @Environment(Workspace.self) private var workspace

    var body: some View {
        Group {
            if let place { Section { } header: { Text(place) } }
            if let tier { Section { CueTierMenu(sessionID: session.sessionID, tier: tier) } }
            Section {
                RowActionButtons(actions: [SessionActions.rename(session, task: pin, in: workspace)], place: .menu)
                if let pin { Button(LocalizedStringResource("打开任务", table: "Menu"), icon: .task) { workspace.openTask(pin.id) } }
                if let link = task {
                    if session.calledBy == nil, !link.bindable.isEmpty { SessionTaskBindItems(session: session, tasks: link.bindable) }
                    if !link.former.isEmpty { FormerSessions(sessions: link.former) }
                }
                HandoffButton(session: session)
                #if os(iOS)
                RemoteMacAction(host: session.hostID)
                #endif
            }
            #if os(macOS)
            Section { SessionPlaceItems(session: session) }
            #endif
            Section {
                RowActionButtons(actions: [SessionActions.later(pin, in: workspace), SessionActions.complete(session, task: pin, in: workspace)].compactMap(\.self), place: .menu)
            }
        }
        .menuIcons()
    }
}

private struct FormerSessions: View {
    let sessions: [SessionState]
    @Environment(Workspace.self) private var workspace

    var body: some View {
        Menu(LocalizedStringResource("更早的会话", table: "Menu"), icon: .recent) {
            ForEach(sessions, id: \.sessionID) { old in
                Button(Dotted(old.title, DateLabel.short(old.stateSince)).visible) { workspace.openSession(old.id, sessionID: old.sessionID) }
            }
        }
    }
}
