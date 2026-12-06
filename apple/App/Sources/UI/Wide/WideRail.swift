import CueStore
import SwiftUI

struct WideRail: View {
    let width: CGFloat
    let sizes: WideMetrics
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @Environment(\.pageActive) private var active

    private var shown: Bool { width > 0 }

    var body: some View {
        rows
            #if os(macOS)
            .padding(.top, Chrome.band)
            .padding(.bottom, Spacing.item)
            #endif
            .padding(.horizontal, Chrome.gutter)
            .frame(width: Chrome.rail)
            .frame(maxHeight: .infinity, alignment: .top)
            .rowContainer(.rect)
            .environment(\.rowSurface, palette.sidebar)
            .background { palette.sidebar.ignoresSafeArea() }
            .environment(\.pageActive, active && shown)
            .frame(width: width, alignment: .leading)
            .allowsHitTesting(shown)
            .readerHidden(!shown)
    }

    private var rows: some View {
        VStack(spacing: Chrome.groupGap) {
            #if os(iOS)
            RailTopTools(sizes: sizes, floating: false)
            #endif
            RailHome()
            RailSessions(data: services.sessionFeed.rail, marked: marked, page: page) { session, opening in
                workspace.openSession(session.id, sessionID: session.sessionID, in: opening == .beside ? .aside : .main)
            }
            RailTools()
        }
    }

    /// 亮的只是窗口里看得见的块：窗口窄到放不下而停在窗口外的会话与页不亮（`WideMetrics.order`）。
    private var marked: Set<String> {
        Set(workspace.shownSessions.filter { sizes.order.contains(.session($0.id)) }.compactMap(\.sessionID))
    }

    private var page: Route? { sizes.order.contains(.page) ? workspace.pageRoute : nil }
}

/// 会话条底下那排全局的钮；手机的侧栏也是这一排（`NarrowSidebar`），在那里两组各垫一块玻璃、浮在列表上。
struct RailTools: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        HStack(spacing: Spacing.tight) {
            HStack(spacing: Spacing.tight) {
                #if os(macOS)
                RailTool(icon: .search, help: "搜索（⌘K）") { workspace.searching.toggle() }.disabled(!workspace.isLibraryReady)
                RailTool(icon: .instruction, help: "技能与规则") { workspace.show(.library) }
                RailTool(icon: .settings, help: "设置（⌘,）") { workspace.show(.settings) }
                UpdateButton().railTool()
                #else
                RailTool(icon: .search, help: "搜索") { workspace.openSearch() }
                RailTool(icon: .instruction, help: "技能与规则") { workspace.push(.library) }
                RailTool(icon: .settings, help: "设置") { workspace.push(.settings) }
                UpdateButton().railTool()
                // 手机上它在 Cue 页的页头
                if workspace.layout == .wide { RemoteMacButton().railTool() }
                #endif
            }
            .modifier(Afloat(inset: Spacing.tight))
            Spacer(minLength: 0)
            RailQuota().modifier(Afloat(inset: Spacing.item))
        }
        .padding(.leading, RailTool.lead)
        .padding(.trailing, RowMetrics.bleed)
        .frame(height: Chrome.control)
        .floatingAbove { NoticeSlot(place: .rail) }
    }

    private struct Afloat: ViewModifier {
        let inset: CGFloat
        @Environment(Workspace.self) private var workspace

        func body(content: Content) -> some View {
            #if os(iOS)
            if workspace.layout == .narrow {
                content.padding(.horizontal, inset).frame(height: Chrome.control).glass(in: .capsule)
            } else {
                content
            }
            #else
            content
            #endif
        }
    }
}

#if os(iOS)
struct RailTopTools: View {
    let sizes: WideMetrics
    let floating: Bool
    @Environment(Workspace.self) private var workspace

    var body: some View {
        HStack(spacing: Spacing.item) {
            tool(.sidebar, "显示或隐藏侧栏（⌃⌘S）") { workspace.toggleRail(sizes) }
                .railWaitingDot(hidden: !workspace.railShown(sizes))
            if floating { CueButton(fits: sizes.cueFits, shown: workspace.cueShown(sizes)).frame(width: Chrome.control, height: Chrome.control) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, floating ? Chrome.lead : RailTool.lead)
    }

    @ViewBuilder private func tool(_ icon: Icon, _ help: LocalizedStringResource, action: @escaping () -> Void) -> some View {
        if floating {
            Button(help, icon: icon, action: action).glassCircle()
        } else {
            RailTool(icon: icon, help: help, action: action)
        }
    }
}

#endif

private struct RailQuota: View {
    @State private var detail = BubbleSwitch(open: DebugHooks.args.layoutOpts.quotaOpen)

    var body: some View {
        QuotaGlance(open: detail.open, height: Chrome.control, cell: true) { detail.toggle() }
            .bubble($detail, width: .fixed(QuotaDetail.width)) { QuotaDetail().padding(QuotaDetail.padding) }
            .refreshesQuota(open: detail.open)
    }
}
