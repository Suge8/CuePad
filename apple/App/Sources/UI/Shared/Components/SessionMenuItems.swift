import CueStore
import SwiftUI

/// 会话页标题的菜单：它那件事分了几步、这条会话叫什么、归哪件事哪个项目、在哪个文件夹里干活。行上的菜单（`SessionActions`）管这一行：并排、置顶、完成、休眠。
struct SessionMenuItems: View {
    let session: SessionState
    let place: String?
    var task: SessionTaskLink?
    var steps: TaskSteps?
    let pin: SessionTask?
    /// 手机的页头没有换档的钮，档在这张菜单里换；宽屏在胶囊里（`CueTierButton`），不给。
    var tier: CueTier?
    @Environment(Workspace.self) private var workspace

    var body: some View {
        Group {
            if let place { Section { } header: { Text(place) } }
            if let steps { StepItems(steps: steps) }
            if let tier { Section { CueTierMenu(sessionID: session.sessionID, tier: tier) } }
            Section {
                RowActionButtons(actions: [SessionActions.rename(session, task: pin, in: workspace)], place: .menu)
                if let pin { Menu(LocalizedStringResource("移到项目", table: "Menu"), icon: CardMenu.Item.move.icon) { MoveProjects(cards: [pin.id], from: pin.project) } }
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

extension SessionMenuItems {
    struct Linked: View {
        let items: SessionMenuItems
        let link: SessionTaskLink.Watch

        var body: some View {
            var items = items
            items.task = link.now
            return items
        }
    }
}

/// 分了几步的，各步做到哪：点了去那一步。
private struct StepItems: View {
    let steps: TaskSteps
    @Environment(Workspace.self) private var workspace

    var body: some View {
        Section {
            ForEach(Array(steps.all.enumerated()), id: \.element.id) { index, step in
                let current = index + 1 == steps.nth
                Button { if !current { workspace.enter(task: step.id) } } label: {
                    Text(verbatim: "\(index + 1). \(step.heading.textGlyphs)")
                    Text(verbatim: step.status == .todo ? String(localized: "未开始") : TaskSpeech.value(step.status))
                    if current { Image(.session) } else if step.status == .done { Image(.checked) }
                }
            }
        } header: {
            Text(LocalizedStringResource("共 \(steps.all.count) 步", table: "Menu"))
        }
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
