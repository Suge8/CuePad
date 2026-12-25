import CueStore
import SwiftUI

struct SessionMenuItems: View {
    let session: SessionState
    let place: String?
    let task: SessionTaskLink?
    let pin: SessionTask?
    let ending: Bool
    /// 手机的页头没有换档的钮，档在这张菜单里换；宽屏在胶囊里（`CueTierButton`），不给。
    var tier: CueTier?
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let open = task?.tasks.filter { $0.task.status != .done } ?? []
        Group {
            if let place { Section { } header: { Text(place) } }
            if let tier { Section { CueTierMenu(sessionID: session.sessionID, tier: tier) } }
            Section {
                ForEach(open) { item in
                    Button(open.count > 1 ? LocalizedStringResource("完成「\(item.task.title)」", table: "Menu") : LocalizedStringResource("完成任务", table: "Menu"), icon: .complete) { workspace.completeTask(item.task.id) }
                }
                if open.isEmpty, let complete = SessionActions.complete(session, task: pin, in: workspace) { RowActionButtons(actions: [complete], place: .menu) }
                if let sleep = SessionActions.sleep(session, task: pin, ending: ending, in: workspace) { RowActionButtons(actions: [sleep], place: .menu) }
            }
            if let former = task?.former, !former.isEmpty {
                Section {
                    Menu(LocalizedStringResource("更早的会话", table: "Menu"), icon: .recent) {
                        ForEach(former, id: \.sessionID) { old in
                            Button(Dotted(old.title, DateLabel.short(old.stateSince)).visible) { workspace.openSession(old.id, sessionID: old.sessionID) }
                        }
                    }
                }
            }
            Section {
                RowActionButtons(actions: [SessionActions.rename(session, task: pin, in: workspace)], place: .menu)
                if let link = task, session.calledBy == nil { SessionTaskBindItems(session: session, link: link) }
                HandoffButton(session: session)
                OpenLivePreviewButton(session: session)
            }
            #if os(macOS)
            Section { SessionPlaceItems(session: session) }
            #endif
            #if os(iOS)
            Section { RemoteMacActions(host: session.hostID) }
            #endif
        }
        .menuIcons()
    }
}

/// 会话菜单里手动开活预览（只 Mac）：会话在本机、栏头还没有预览钮时才给。
struct OpenLivePreviewButton: View {
    let session: SessionState
    @Environment(Workspace.self) private var workspace

    var body: some View {
        #if os(macOS)
        if workspace.livesHere(session), workspace.liveButton(session.id) == nil {
            Button(LocalizedStringResource("打开活预览", table: "Menu"), icon: .livePreview) { workspace.openLivePreview(session) }
        }
        #endif
    }
}

extension Workspace {
    func completeTask(_ id: UUID) {
        attempt { try await self.confirmComplete(id, anchored: false) }
    }
}
