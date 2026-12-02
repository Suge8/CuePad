#if os(iOS)
import CueStore
import SwiftUI

struct NarrowSidebarBar: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let givesWay = workspace.noticeOnHead
        // 这一排不放进 `GlassEffectContainer`：容器里的玻璃钮排在系统菜单之上接点按，"更多"与范围菜单盖在这一排上的第一项（搜索、全部项目）点不动（模拟器真实时长的点按实测）
        SidebarRow {
            HStack(spacing: SidebarRow.gap) {
                PlacesMenu()
                UpdateButton()
                switch workspace.navigationPane {
                case .projects: circle("新建项目", icon: .add) { workspace.projectForm = .init() }
                case .progress: ScopeButton()
                }
            }
            .modifier(GiveWay(hidden: givesWay))
            ViewThatFits(in: .horizontal) {
                panes(titles: true)
                panes(titles: false)
            }
            .dynamicTypeSize(...FloatingHeaderLayout.largestType)
            .modifier(GiveWay(hidden: givesWay))
            QuotaButton().modifier(GiveWay(hidden: givesWay))
            cue
        }
        .glassCircle()
        .dynamicTypeSize(...FloatingHeaderLayout.largestType)
        .padding(.horizontal, FloatingHeaderLayout.margin)
        .environment(\.headerGivesWay, givesWay)
        .animation(NoticeBanner.giveWay(givesWay), value: givesWay)
    }

    private func circle(_ title: LocalizedStringResource, icon: Icon, action: @escaping () -> Void) -> some View {
        Button(title, icon: icon, action: action).help(Text(title))
    }

    private func panes(titles: Bool) -> some View {
        PaneSegment(
            items: [.init(value: NavigationPane.projects, title: "项目", icon: .projects), .init(value: .progress, title: "进展", icon: .task)],
            selection: workspace.navigationPane, titles: titles, select: workspace.selectPane)
            .frame(height: FloatingHeaderLayout.height - PaneMetrics.inset * 2)
            .padding(PaneMetrics.inset)
            .glass(in: .capsule, interactive: true)
            .fixedSize()
    }

    private var cue: some View {
        Button { workspace.select(.cue) } label: {
            Label { Text(verbatim: workspace.cue.name) } icon: { CueAvatar(workspace.cue.beat, size: .row).relaySpot(cue: .entry) }
        }
        .accessibilityIdentifier("narrow-cue")
    }
}

private struct PlacesMenu: View {
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services

    var body: some View {
        Menu {
            Button("搜索", icon: .search) { workspace.openSearch() }
            Divider()
            Button("归档", icon: .archive) { workspace.push(.archive) }
            Button("回收站", icon: .trash) { workspace.push(.trash) }
            Divider()
            Button { workspace.push(.settings) } label: {
                Label("设置", icon: .settings)
                if let alert = services.syncing.macAlert { Text(alert.title) }
            }
        } label: {
            Label { Text("更多") } icon: { Image(.more).imageScale(.large).frame(width: Chrome.icon, height: Chrome.icon) }
        }
        .menuStyle(.button)
        .help(Text("更多"))
        .accessibilityValue(services.syncing.macAlert?.title ?? "")
    }
}

private struct ScopeButton: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let current = workspace.catalog?.project(workspace.scopedProject)
        Menu { ProjectScopePicker() } label: {
            Label {
                Text("项目范围")
            } icon: {
                if let current { ProjectGlyph(project: current, size: Self.glyph) } else { Image(.filter) }
            }
        }
        .menuStyle(.button)
        .help(Text("项目范围"))
        .accessibilityValue(Text(current?.shownName ?? String(localized: "全部项目")))
        .sensoryFeedback(.selection, trigger: current?.id)
    }

    private static let glyph: CGFloat = 15
}

/// 页头这一排宽度固定，只放最紧的一家：两家起就把项目、进展挤成只剩图标。读屏照样念前三家。
private struct QuotaButton: View {
    /// 系统玻璃胶囊钮左右留的边比圆钮宽这么多（iOS 27 模拟器量的）：收回来，一家一个数时与旁边的圆钮同宽
    private static let capsuleTrim: CGFloat = 5
    @State private var open = DebugHooks.args.layoutOpts.quotaOpen
    @Environment(AppServices.self) private var services

    var body: some View {
        let quotas = services.accountQuotas.items
        Button { open.toggle() } label: {
            Moments(next: quotas.nextReset(after:)) { now in
                let entries = QuotaMeter.glance(quotas, inUse: services.quotasInUse, at: now)
                QuotaGlanceFace(entries: QuotaGlance.tightest(1, of: entries), spoken: entries.prefix(3), percent: false)
            }
            .frame(minWidth: GlassIconLabel.face, minHeight: GlassIconLabel.face)
            .padding(.horizontal, -Self.capsuleTrim)
        }
        .buttonBorderShape(.capsule)
        .help(Text("额度"))
        .accessibilityHint(quotas.isEmpty ? "看怎么才会有额度" : "看每个窗口还剩多少、几时重置")
        .popup(isPresented: $open) { QuotaDetail().padding(Spacing.panel) }
        .debugExposesQuota { open.toggle() }
        .refreshesQuota(open: open)
    }
}

private struct GiveWay: ViewModifier {
    let hidden: Bool

    func body(content: Content) -> some View {
        content.opacity(hidden ? 0 : 1).allowsHitTesting(!hidden).readerHidden(hidden)
    }
}

private struct SidebarRow: Layout {
    static let gap = Spacing.glyph

    private var row: CGFloat { FloatingHeaderLayout.height }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.reduce(0, +) + 3 * Self.gap, height: row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let quota = subviews[2].sizeThatFits(.unspecified).width, cue = subviews[3].sizeThatFits(.unspecified).width
        let left = subviews[0].sizeThatFits(.unspecified).width, right = quota + Self.gap + cue
        // 中间那组在屏幕正中放得下就放正中，放不下（额度钮写着数、比圆钮宽）就放在左右两组之间，不为对称把标题挤掉
        let span = max(bounds.width - left - right - 2 * Self.gap, 0)
        let segment = subviews[1].sizeThatFits(ProposedViewSize(width: span, height: row)).width
        let centered = segment / 2 + max(left, right) + Self.gap <= bounds.width / 2
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: .unspecified)
        subviews[1].place(at: CGPoint(x: centered ? bounds.midX : bounds.minX + left + Self.gap + span / 2, y: bounds.minY), anchor: .top,
                          proposal: ProposedViewSize(width: span, height: row))
        subviews[2].place(at: CGPoint(x: bounds.maxX - cue - Self.gap, y: bounds.minY), anchor: .topTrailing, proposal: .unspecified)
        subviews[3].place(at: CGPoint(x: bounds.maxX, y: bounds.minY), anchor: .topTrailing, proposal: .unspecified)
    }
}
#endif
