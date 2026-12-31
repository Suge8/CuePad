#if os(iOS)
import CueStore
import SwiftUI

struct ProgressScreen: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.headInset) private var inset
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var shown: TaskBoard?

    var body: some View {
        page.showingBoard($shown)
    }

    @ViewBuilder private var page: some View {
        if workspace.layout == .wide {
            boardView
                .padding(.top, (Chrome.band - BoardColumnHeader.height) / 2 - BoardCardMetrics.inset)
                .boardBlank(blank)
                // 最顶那一排就是玻璃列头，系统在状态栏下垫的那层雾会把它们盖淡
                .scrollEdgeEffectHidden(true, for: .top)
                .navigationTitle(Text("进展"))
        } else {
            boardView
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .boardBlank(blank)
                // 页头只写此刻看的是哪个项目，点开换一个：这一页是"进展"由底栏选中的那格说，页头再写一遍、项目名挤成第二行小字，被说多余
                .floatingHeader(.verbatim(scopeName), menu: { ProjectScopePicker() }, detail: {
                    if !abreast { AwayMark(macs: self.board.only(workspace.scopedProject).away(at: workspace.services.speech)).font(Typography.toolbarSubtitle) }
                }) { if !abreast { BoardAdd() } }
        }
    }

    private var scopeName: String {
        workspace.catalog?.project(workspace.scopedProject)?.shownName ?? String(localized: "全部项目")
    }

    private var boardView: some View {
        let scope = workspace.scopedProject
        let board = self.board.only(scope)
        return Group {
            if workspace.layout == .wide {
                BoardColumns(board: board, leading: inset.leading, trailing: inset.trailing, scoped: true)
            } else if abreast {
                BoardColumns(board: board, leading: Spacing.page, trailing: Spacing.page)
            } else {
                BoardOverview(board: board)
            }
        }
        .transaction(value: scope) { $0.disablesAnimations = true }
    }

    /// 手机横着拿：四列并排放得下。
    private var abreast: Bool { verticalSizeClass == .compact }

    private var board: TaskBoard { shown ?? workspace.lineup.board }

    private var blank: Bool { board.isBlank }
}
#endif
