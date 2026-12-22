#if os(iOS)
import CueStore
import SwiftUI

struct ProgressScreen: View {
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.underCue) private var under
    @Environment(\.headInset) private var inset
    @State private var shown: TaskBoard?

    var body: some View {
        page.showingBoard($shown)
    }

    @ViewBuilder private var page: some View {
        if workspace.layout == .wide {
            boardView
                .padding(.leading, WideMetrics.boardLead(inset))
                .padding(.trailing, under > 0 ? 0 : inset.trailing - BoardCardMetrics.inset)
                .padding(.top, -BoardCardMetrics.inset)
                .boardBlank(blank, trailing: under)
                // 最顶那一排就是玻璃列头，系统在状态栏下垫的那层雾会把它们盖淡
                .scrollEdgeEffectHidden(true, for: .top)
                .navigationTitle(Text("进展"))
        } else {
            boardView
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .boardBlank(blank, trailing: 0, words: !rows)
                // 页头只写此刻看的是哪个项目，点开换一个：这一页是"进展"由底栏选中的那格说，页头再写一遍、项目名挤成第二行小字，被说多余
                .floatingHeader(.verbatim(scopeName), menu: { ProjectScopePicker() }, detail: { HeaderDetail(text: nil) }) {}
        }
    }

    private var scopeName: String {
        workspace.catalog?.project(workspace.scopedProject)?.shownName ?? String(localized: "全部项目")
    }

    private var boardView: some View {
        let scope = workspace.scopedProject
        let board = self.board.only(scope)
        return Group {
            if rows {
                PhoneBoard(board: board)
            } else {
                BoardColumns(board: board, margin: workspace.layout == .wide ? 0 : 12, tail: under)
            }
        }
        .transaction(value: scope) { $0.disablesAnimations = true }
    }

    private var board: TaskBoard { shown ?? services.sessionFeed.board }

    private var blank: Bool { board.isBlank }

    /// 手机竖屏：四列排成四行（`PhoneBoard`）。
    private var rows: Bool { verticalSizeClass != .compact && sizeClass != .regular }
}
#endif
