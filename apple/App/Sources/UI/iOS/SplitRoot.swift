#if os(iOS)
import CueStore
import SwiftUI

struct SplitRoot: View {
    @Environment(Workspace.self) private var workspace
    @Environment(ModalHost.self) private var modals: ModalHost?
    @Environment(\.palette) private var palette
    @State private var focus = WideFocus()

    var body: some View {
        let covered = modals?.modal?.inPage == true
        WideShell(focus: focus, covered: covered) { sizes, index in
            EdgeInsets(top: 0, leading: index == 0 ? Chrome.headLead(rail: sizes.rail) : Spacing.page, bottom: 0, trailing: Spacing.page)
        } rail: { sizes, width in
            WideRail(width: width, sizes: sizes)
        } tools: { sizes in
            if !sizes.fill, !workspace.railShown(sizes) { RailTopTools(sizes: sizes, floating: true) }
        } cue: { _ in
            // 读的是 Cue 这一块自己的下安全区（横条或键盘，跟着键盘的动画变），玻璃往下伸到块底、里面按它让：
            // 不用 ignoresSafeArea 伸：键盘那一截它伸不过去（实测只伸出几十点，里面挤成一团）
            GeometryReader { proxy in
                let bottom = proxy.safeAreaInsets.bottom
                cue(bottom: bottom).frame(height: proxy.size.height + bottom)
            }
        }
        .background(palette.desk)
        .background { RootShortcuts(focus: focus) }
        .overlay { SearchLayer() }
        // 顶上没有提示时也藏：空着的一层报「不藏」，旁白会把它当成一个元素，一进来先停在它上面
        .overlay(alignment: .top) { NoticeBanner().readerHidden(covered || !workspace.noticeOnHead) }
        .environment(\.wideWindowID, focus.windowID)
        .onChange(of: covered) { DebugHooks.readerLayers(outsideCue: covered, drawer: workspace.cueDrawer) }
    }

    private func cue(bottom: CGFloat) -> some View {
        CuePage()
            .environment(\.headerHost, .panel)
            .modifier(KeyboardHold())
            .safeAreaPadding(.top, CuePanel.float)
            .safeAreaPadding(.bottom, max(0, bottom - CuePanel.float))
            .clipShape(.rect(cornerRadius: CuePanel.radius))
            .cuePanel()
    }
}

/// ⌘K 的面板，同 Mac（`keptPanel` 的 `BareStage`）：压暗的幕上、主区里离顶 `inputTop`，从点的钮长开、原路收回；
/// 开过一次就留着（再开时停在上次的位置上长开，不重建），关着时不接点按、不进读屏。点幕或 Esc 收起。
private struct SearchLayer: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var mounted = false
    @State private var grown = false
    @State private var from: CGRect?

    var body: some View {
        let open = workspace.searching
        ZStack {
            if open {
                palette.backdrop.ignoresSafeArea().readerHidden(true).transition(.opacity)
                    .onTapGesture { workspace.closeSearch() }
            }
            if mounted {
                GeometryReader { proxy in
                    SearchPalette()
                        .frame(maxWidth: .infinity)
                        .padding(.top, proxy.size.height * WideMetrics.inputTop)
                        .padding(workspace.wideSizes?.mainInsets ?? EdgeInsets())
                        .padding(.horizontal, Spacing.page)
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
                }
                .modifier(Growing(progress: grown || reduceMotion ? 1 : 0, source: from))
                .opacity(open || !reduceMotion ? 1 : 0)
                .allowsHitTesting(open)
                .readerHidden(!open)
                .accessibilityAddTraits(.isModal)
                .pageActive(open)
            }
        }
        .animation(Motion.fade, value: open)
        .onChange(of: open, initial: true) {
            // 起点在开的那一刻记下，收起时原路回到那颗钮，不回到点幕的那一下；⌘K 开的没有按下处，从上沿正中长
            if open { mounted = true; from = workspace.press.source.rect }
            withAnimation(Motion.spatial(Motion.nudge, reduceMotion: reduceMotion)) { grown = open }
        }
    }
}

/// 宽屏一块里的内容（`PageLayer`、`SessionLayer`、`CoverLayer` 摆它）：页与会话在各自的导航栈里，页里的链接经它交给 `Workspace.show`。
struct RouteBody: View {
    let route: Route?
    let column: Workspace.Column
    @Environment(\.underCue) private var under
    @Environment(\.palette) private var palette

    var body: some View {
        switch route {
        case nil: EmptyView()
        case .libraryFile(let file)?: RouteView(route: .libraryFile(file)).environment(\.headerHost, .column).background(palette.desk)
        case let route?: RouteStack(route: route, column: column).padding(.trailing, route == .progress ? 0 : under)
        }
    }
}

private struct RouteStack: View {
    let route: Route
    let column: Workspace.Column
    @Environment(Workspace.self) private var workspace

    var body: some View {
        NavigationStack(path: Binding<[Route]>(get: { [] }, set: { if let route = $0.last { workspace.show(route) } })) {
            RouteView(route: route, column: column)
                .environment(\.headerHost, route == .search ? .panel : .column)
                .toolbarVisibility(.hidden, for: .navigationBar)
                .navigationDestination(for: Route.self) { RouteView(route: $0) }
        }
    }
}
#endif
