import CueStore
import SwiftUI

/// 页那一块的栏头：胶囊（`PaneTitle`）在左上角，这一页直接可点的钮挨着它。进展没有胶囊，栏头是看板自己的列头。
struct WideColumnHead: View {
    let column: Workspace.Column
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services

    var body: some View {
        let page = workspace.pageRoute
        HStack(spacing: Spacing.item) {
            if page == .progress { ProjectScopeSlot() } else if let page { title(page) }
            PageTopButton()
            Spacer(minLength: Spacing.item)
            #if os(macOS)
            if page != .progress || SyncAlertSlot.needed(services) { SyncAlertSlot() }
            #endif
        }
    }

    private var close: (() -> Void)? { workspace.isSplit ? { workspace.closeColumn(column) } : nil }

    private var shelf: PaneCrumb { .init(title: String(localized: "项目")) { workspace.select(.shelf) } }

    @ViewBuilder private func title(_ page: Route) -> some View {
        switch page {
        case .lane(let lane):
            PaneTitle(crumb: .init(title: String(localized: "进展")) { workspace.select(.progress) }, title: lane.title, handle: .page(page), close: close, tools: { LaneTools(column: lane, board: workspace.lineup.board.only(workspace.scopedProject)) })
        case .project(let id):
            if let project = workspace.catalog?.project(id) {
                PaneTitle(crumb: shelf, title: project.shownName, handle: .page(page), close: close, menu: {
                    ProjectActions(project: project, folders: false)
                }, tools: { ProjectHeadTools(project: project) })
            }
        case .folder(let id):
            if let folder = workspace.catalog?.folder(id) {
                PaneTitle(crumb: .init(workspace.catalog?.project(folder.projectID), in: workspace), title: folder.name, handle: .page(page), close: close, menu: {
                    CardActions(card: folder.card)
                })
            }
        #if os(iOS)
        case .projectFolder(let place): ProjectFolderHead(place: place, handle: .page(page), close: close)
        #endif
        case .shelf:
            PaneTitle(title: String(localized: "项目"), handle: .page(page), close: close, tools: {
                NewProjectButton()
                Button("归档", icon: .archive) { workspace.show(.archive) }.help("归档")
                Button("回收站", icon: .trash) { workspace.show(.trash) }.help("回收站")
            })
        case .archive: PaneTitle(crumb: shelf, title: String(localized: "归档"), handle: .page(page), close: close)
        case .trash: PaneTitle(crumb: shelf, title: String(localized: "回收站"), handle: .page(page), close: close, tools: { EmptyTrashButton() })
        case .library:
            PaneTitle(title: String(localized: "技能与规则"), handle: .page(page), close: close)
            LibraryPanesSlot()
        case .settings: PaneTitle(title: String(localized: "设置"), handle: .page(page), close: close)
        case .conflicts: PaneTitle(title: String(localized: "两个版本"), handle: .page(page), close: close)
        default: EmptyView()
        }
    }
}

struct NewProjectButton: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        Button("新建项目", icon: .add) { workspace.projectForm = .init() }
            .help("新建项目")
    }
}

private struct LibraryPanesSlot: View {
    var body: some View {
        LibraryPanes()
            .frame(height: PaneMetrics.square)
            .padding(PaneMetrics.inset)
            .glass(in: .capsule)
            .fixedSize()
    }
}
