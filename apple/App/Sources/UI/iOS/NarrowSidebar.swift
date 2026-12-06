#if os(iOS)
import CueStore
import SwiftUI

/// 手机的侧栏：去哪个项目、回哪个等你的会话，底下是那排全局的钮（`RailTools`）。
/// 没有自己的底：压在蒙了毛玻璃的那一页上（`NarrowRoot`），页的颜色透上来。字靠左排成窄窄一列，行尾不摆东西，右边空着。
/// 项目是去处，大字；等你的会话小一档。项目底下的会话与开新会话在项目页里，这里不展开（宽屏的会话条才展开，`RailSessions`）。
struct NarrowSidebar: View {
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette

    private static let lead: CGFloat = 28
    private static let row: CGFloat = 48

    var body: some View {
        let rows = SessionRailRows(services.sessionFeed.rail, pulse: workspace.pulse)
        let running = Dictionary(grouping: rows.advancing.filter(\.pulse.isRunning)) { $0.session.projectID ?? Project.defaultID }.mapValues(\.count)
        let all = workspace.catalog?.projects ?? []
        let listed = RailSessions.listed(all) { running[$0.id] != nil || $0.isPinned || workspace.mainRoute == .project($0.id) }
        VStack(spacing: Spacing.item) {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.part) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(listed) { project($0, running: running[$0.id] ?? 0) }
                        if listed.count < all.count { everyProject(all.count) }
                    }
                    if !rows.waiting.isEmpty {
                        VStack(alignment: .leading, spacing: 0) {
                            SectionHeader(Dotted(TaskBoard.Column.waiting.title), level: .group, count: rows.waiting.count, countInk: TaskBoard.Column.waiting.countInk(palette))
                                .railGroupHeader()
                            ForEach(rows.waiting) { session($0) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Spacing.page)
            }
            .scrollIndicators(.hidden)
            // 底下淡出一截、不从那排钮之间穿过；上面照旧滑到左上角那颗钮与状态栏底下
            .mask {
                VStack(spacing: 0) {
                    Color.black.ignoresSafeArea(edges: .top)
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: Chrome.fade)
                }
            }
            // 字只占左边那一列，列的右边不接点按（落到底下那层毛玻璃上，收回）；底下那排钮铺满整宽，两组各靠一边
            .containerRelativeFrame(.horizontal, alignment: .leading) { width, _ in NarrowSlide.reach(in: width) }
            .frame(maxWidth: .infinity, alignment: .leading)
            RailTools().padding(.leading, Spacing.page - RailTool.lead).padding(.trailing, Spacing.page - RowMetrics.bleed)
        }
        .padding(.bottom, Spacing.item)
        .safeAreaPadding(.top, FloatingHeaderLayout.root + Bars.contentGap)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private func project(_ project: Project, running: Int) -> some View {
        Button { workspace.show(.project(project.id)) } label: {
            line(height: Self.row) {
                ProjectGlyph(project: project, size: Glyph.largeSize)
            } rest: {
                Text(verbatim: project.shownName).font(Typography.heading).foregroundStyle(palette.ink).lineLimit(1)
                if running > 0 {
                    HStack(spacing: Spacing.tight) {
                        BoardLaneMark(column: .advancing, size: 12)
                        Text(running, format: .number).font(Typography.caption).foregroundStyle(palette.ink3)
                    }
                }
            }
        }
        .buttonStyle(PressStyle(.button))
        .contextMenu { ProjectActions(project: project) }
        .accessibilityLabel(Text(verbatim: project.shownName))
        .accessibilityValue(running > 0 ? Text("\(running) 工作中") : Text(verbatim: ""))
    }

    private func everyProject(_ count: Int) -> some View {
        Button {
            workspace.turn(to: .projects)
            workspace.sidebarOpen = false
        } label: {
            line(height: ControlSize.regular.height) { EmptyView() } rest: {
                Text("全部项目").font(Typography.body).foregroundStyle(palette.ink3)
                Text(count, format: .number).font(Typography.caption).foregroundStyle(palette.ink3)
            }
        }
        .buttonStyle(PressStyle(.button))
    }

    private func session(_ item: SessionRailRows.Item) -> some View {
        Button { workspace.openSession(item.session.id, sessionID: item.session.sessionID) } label: {
            line(height: ControlSize.regular.height) {
                if let waiting = item.waiting { StateGlyph(status: waiting).font(Glyph.control) }
            } rest: {
                Text(verbatim: item.name).font(Typography.body).foregroundStyle(palette.ink).lineLimit(1)
            }
        }
        .buttonStyle(PressStyle(.button))
        .contextMenu { SessionActions(session: item.session, task: item.task) }
        .accessibilityLabel(Text(verbatim: item.name))
    }

    private func line(height: CGFloat, @ViewBuilder lead: () -> some View, @ViewBuilder rest: () -> some View) -> some View {
        HStack(spacing: Spacing.group) {
            lead().frame(width: Self.lead)
            HStack(spacing: Spacing.item) { rest() }
        }
        .frame(height: height)
        .contentShape(.rect)
    }
}
#endif
