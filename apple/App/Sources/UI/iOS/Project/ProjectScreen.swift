#if os(iOS)
import CueStore
import SwiftUI

struct ProjectScreen: View {
    let projectID: UUID
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.palette) private var palette
    @State private var data: ProjectPageData?
    @State private var position = ScrollPosition()
    @State private var anchor = TaskFoldAnchor()
    @State private var arrangement: WallArrangement?
    @State private var pane = Pane.work
    @State private var sessions: SessionListData?
    @State private var moreSessions = 0
    @State private var doneShown = ProjectPageData.donePage

    private enum Pane { case work, sessions }

    private struct Head: ViewModifier {
        let project: Project?
        let panes: AnyView?

        func body(content: Content) -> some View {
            let title = LocalizedStringResource.verbatim(project?.shownName ?? "")
            if let panes {
                content.floatingHeader(title, center: { panes }, trailing: { tools })
            } else {
                content.floatingHeader(title) {
                    if let project { ProjectActions(project: project, folders: false) }
                } detail: {
                } trailing: { tools }
            }
        }

        @ViewBuilder private var tools: some View {
            if let project { ProjectHeadTools(project: project) }
        }
    }

    var body: some View {
        GeometryReader { page in scroll(above: page.safeAreaInsets.top) }
    }

    private func scroll(above: CGFloat) -> some View {
        ScrollView {
            if let data, let arrangement { content(data, arrangement, above: above) }
        }
        .scrollPosition($position)
        .taskFoldScroll(anchor)
        .modifier(Head(project: project, panes: sizeClass == .compact && project != nil ? AnyView(panes) : nil))
        .compactFocus(open: data?.tasks.roots.count ?? 0, shown: sizeClass == .regular && data?.tasks.isEmpty == false, position: $position)
        .observing(services.store, id: ProjectPageData.Reading(project: projectID, doneShown: doneShown), into: dataBinding, onError: workspace.fail) {
            [projectID, doneShown] store in try ProjectPageData.read(projectID, doneShown: doneShown, from: store)
        }
        .observing(services.store, id: SessionListData.Key(filter: .init(text: "", project: projectID), limit: sessionLimit, moment: services.speech),
                   into: $sessions, onError: workspace.fail) { [projectID, limit = sessionLimit, moment = services.speech] store in
            try SessionListData.read(text: "", project: projectID, historyLimit: limit, at: moment, from: store)
        }
        .onDayChange { rearrange() }
        .background { ForEach(workspace.folders(of: projectID)) { Color.clear.followingFolder($0, .visible) } }
    }

    /// 手机上页头以下，项目那片颜色占多高
    private static let crown: CGFloat = 148

    private var sessionLimit: Int { ProjectSessions.cap + moreSessions }

    @ViewBuilder
    private func content(_ data: ProjectPageData, _ arrangement: WallArrangement, above: CGFloat) -> some View {
        // 任务区不进懒加载栈：在懒加载栈的一格里时，收起后按 id 滚回"收起"那一行会偏出一屏（`TaskFoldAnchor`）
        let paned = sizeClass == .compact && data.project != nil
        VStack(alignment: .leading, spacing: Spacing.part) {
            if paned, let project = data.project {
                name(project).frame(maxWidth: .infinity, minHeight: Self.crown, alignment: .topLeading)
                    .background { ProjectCrown(project: project, above: above).padding(.horizontal, -Spacing.page) }
            }
            TurnStack {
                if paned, pane == .sessions {
                    ProjectSessions(project: projectID, list: sessions, extra: $moreSessions)
                        .transition(Motion.turn(from: .trailing))
                } else {
                    ProjectSplit(project: paned ? nil : data.project, gap: Spacing.section) {
                        if data.project != nil { ProjectTasks(data: data, position: $position, doneShown: $doneShown, anchor: anchor) }
                        ProjectWall(data: data, arrangement: arrangement)
                    }
                    .transition(Motion.turn(from: .leading))
                }
            }
        }
        .animation(Motion.travel, value: data.tasks.roots.count)
        .padding(.horizontal, Spacing.page)
        .padding(.bottom, Spacing.section)
        .cardDragStage()
    }

    private var panes: some View {
        let live = (sessions?.pinned.count ?? 0) + (sessions?.now.count ?? 0)
        return PaneSegment(
            items: [.init(value: Pane.work, title: "内容"), .init(value: .sessions, title: "会话", badge: live)],
            selection: pane) { pane = $0 }
            .padding(PaneMetrics.inset)
            .headerPiece()
    }

    private func name(_ project: Project) -> some View {
        Menu { ProjectActions(project: project, folders: false) } label: {
            HStack(spacing: Spacing.item) {
                Text(verbatim: project.shownName).font(Typography.heading).foregroundStyle(palette.ink).lineLimit(1)
                Chevron(.expand).foregroundStyle(palette.ink2)
            }
            .padding(.horizontal, Spacing.tight).contentShape(.rect)
        }
        .accessibilityAddTraits(.isHeader)
    }

    /// 名称、目录与计数取自项目目录，推入的第一帧就是最终值：导航栏标题在推入时定下，之后再换会让整页跳一下。
    private var project: Project? { workspace.catalog?.project(projectID) }

    private var dataBinding: Binding<ProjectPageData?> {
        Binding(get: { data }, set: { data = $0; rearrange() })
    }

    private func rearrange() {
        if let data { WallArrangement.rearrange($arrangement, with: data.wall) }
    }
}

/// 手机上项目页的顶：它的颜色铺到屏幕顶，下沿散成细沙落进页里，同待办那一页的天（`TodoSky`）
private struct ProjectCrown: View {
    let project: Project
    /// 页头底下起往上还有多少（状态栏与页头）
    let above: CGFloat

    var body: some View {
        GeometryReader { box in
            ProjectCoverImage(project, fade: 46)
                .frame(width: box.size.width, height: box.size.height + above).offset(y: -above)
                // 往下拉过头时颜色停在屏幕顶上，不露出它上面的页底
                .visualEffect { effect, proxy in effect.offset(y: -max(0, proxy.frame(in: .global).minY - above)) }
        }
        .allowsHitTesting(false)
    }
}
#endif
