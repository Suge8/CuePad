#if os(iOS)
import CueStore
import SwiftUI

/// 看板的一列单独开成一页（`Route.lane`），从总览点进来：卡、排序与动作同四列并排时的那一列（`BoardColumn`），页头是它的头。
struct LanePage: View {
    let column: TaskBoard.Column
    @Environment(Workspace.self) private var workspace
    @State private var shown: TaskBoard?

    var body: some View {
        let board = (shown ?? workspace.lineup.board).only(workspace.scopedProject)
        GeometryReader { page in
            let inset = page.safeAreaInsets
            BoardColumn(
                column: column, board: board,
                room: LaneRoom(above: inset.top, whole: page.size.height + inset.top + inset.bottom))
        }
        .transaction(value: workspace.scopedProject) { $0.disablesAnimations = true }
        .boardStage()
        .showingBoard($shown)
        .floatingHeader(.verbatim(column.title)) {
            if column.light { ProjectScopeSlot() }
            LaneTools(column: column, board: board)
        }
    }
}

/// 总览页头上的加号：四列各在自己列头上加，总览里没有列头，都收在这一颗里。
struct BoardAdd: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        Menu {
            Button(LocalizedStringResource("添加任务", table: "Menu"), icon: .task) { workspace.openNewTask() }
            Button(LocalizedStringResource("新会话", table: "Menu"), icon: .session) { workspace.openNewSession(in: workspace.scopedProject) }
        } label: {
            Label("添加", icon: .add)
        }
        .accessibilityLabel("添加")
    }
}
#endif
