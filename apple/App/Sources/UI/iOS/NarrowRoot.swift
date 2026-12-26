#if os(iOS)
import CueStore
import SwiftUI

/// 手机的根：底部几格（`NarrowTab`），每格一摞自己的导航栈，换格各自停在原处；左边藏着侧栏（`NarrowSidebar`），拉出来时这几格留在原处、照常活着（不停、不重读），只是糊开，一片天色（`SidebarVeil`）连同侧栏从左边铺到它上面。
/// 格、每格那一摞与侧栏开没开只记在 `NarrowNavigation`，这里把它画出来、把系统导航栈的滑回与手指的拖动写回去。
/// 几格都挂着、不在眼前的藏起（读屏读不到藏着的）：去过的那几格，与预热开始后（`Workspace.prewarmed`）全部；藏着时先读好数据（`pagePrefetch`），
/// 第一次换过去只是露出来（进展页现建要 440 毫秒，模拟器）。底栏自己画（`NarrowTabBar`，系统的玻璃），各页经 `RouteView` 按它让出底边。
/// 换格是当场换（同宽屏会话条换页），动的只有底栏上那块玻璃。
/// 否决过系统的 `TabView`（藏掉它自己的栏）：窗口关掉后 UIKit 还攥着它那一层，连带整棵视图、工作区与资料库不放
/// （iOS 27 模拟器，`leaks --traceTree`：库 ← 工作区 ← 回复框的文本视图 ← UIKit 的待更新集合；换成这样挂就放掉）。
struct NarrowRoot: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.palette) private var palette
    @State private var slide = NarrowSlide()
    @State private var keyboardUp = false
    @State private var visited: Set<NarrowTab> = []
    /// 哪几格的根页此刻把画铺到了底栏后面（`NarrowFloorCovered`）：几格都挂着，各报各的，底栏按眼前那一格取。
    @State private var pictured: Set<NarrowTab> = []

    var body: some View {
        let open = workspace.sidebarOpen, progress = slide.progress
        ZStack(alignment: .leading) {
            tabs
                .environment(\.sidebarVeils, progress > 0.5)
                .modifier(PageHaze(progress: progress))
                .overlay {
                    // 天色那一层（`SidebarVeil`）与侧栏是一整张（`NarrowSlide.sheet`），从左边平移进来、收回去，软边一直领在侧栏那一列前面；侧栏压在它上面，没有自己的板。
                    // 否决过整屏原地淡入淡出：收回时底下那一页被整张盖着、等侧栏滑走大半才一下子淡出来，像重新载入了一遍（深色下这层近乎不透，最明显）。
                    // 点侧栏那一列右边空着的地方收回。
                    SidebarVeil(period: CueSky.period(dark: palette.dark), progress: progress)
                        .contentShape(.rect)
                        .onTapGesture { workspace.sidebarOpen = false }
                        .allowsHitTesting(open)
                        .readerHidden(true)
                }
                .readerHidden(open)
            // 藏着的侧栏不进启动的第一帧（真机 17 Pro 冷启动排第一帧要 1.15 秒），预热时再排，拉出来时已经在。
            // 藏着时先把展开的项目底下的会话读好（`pagePrefetch`）：不然第一次拉出来的那一帧在主线程上读库，起步卡一下、行在滑的半路冒出来
            if open || progress > 0 || workspace.prewarmed {
                NarrowSidebar()
                    .visualEffect { effect, proxy in effect.offset(x: NarrowSlide.shift(progress, in: proxy.size.width, lead: proxy.safeAreaInsets.leading)) }
                    .allowsHitTesting(progress == 1)
                    .readerHidden(!open)
                    .pageActive(open)
                    .environment(\.pagePrefetch, !open)
            }
        }
        .gesture(NarrowPan(slide: slide, workspace: workspace, reduceMotion: reduceMotion))
        .sensoryFeedback(.impact(weight: .light), trigger: open)
        .onChange(of: open, initial: true) { old, open in
            slide.set(open: open, reduceMotion: reduceMotion)
            if open { Self.dropKeyboard() }
            // 换了一层给读屏：等这一帧把藏起的那层交出去再报，焦点才落到新的一层，不留在藏起的钮上
            if old != open { Task { await NextFrame.drawn(); AccessibilityNotification.ScreenChanged(nil).post() } }
        }
    }

    /// 盖住的、藏起的页里不留着键盘。
    private static func dropKeyboard() { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }

    private var tabs: some View {
        let current = workspace.narrowTab
        return ZStack {
            ForEach(NarrowTab.allCases, id: \.self) { tab in
                if tab == current || visited.contains(tab) || workspace.prewarmed {
                    NarrowStack(tab: tab)
                        // 底栏的玻璃是带着弹簧滑过去的（`NarrowTabBar`），整页的显隐不跟着那段动画：两整页叠着淡是一片重影
                        .animation(nil) { $0.opacity(tab == current ? 1 : 0) }
                        .allowsHitTesting(tab == current)
                        .readerHidden(tab != current)
                        .onPreferenceChange(NarrowFloorCovered.self) { covered in
                            if covered { pictured.insert(tab) } else { pictured.remove(tab) }
                        }
                }
            }
        }
        .onChange(of: current, initial: true) {
            visited.insert(current)
            // 藏起的那一格里不留着键盘
            Self.dropKeyboard()
        }
        // 一直为真、不随换格翻：翻一次环境，两格里整页的文字、按钮、玻璃都跟着重算（换格从 44 涨到 60 毫秒，模拟器）
        .environment(\.pagePrefetch, true)
        .environment(\.narrowBarClearance, keyboardUp ? 0 : NarrowTabBar.clearance)
        .overlay(alignment: .bottom) {
            NarrowTabBar(overPicture: pictured.contains(current) && workspace.mainRoute == current.root)
                .opacity(keyboardUp ? 0 : 1)
                .animation(Motion.fade, value: keyboardUp)
                // 键盘起来时留在原处被它盖住，不跟着顶到键盘上方
                .ignoresSafeArea(.keyboard, edges: .bottom)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
    }
}

/// 这几格留在原处，侧栏开着时糊开：右边空着的一条里它透上来，糊到认得出是哪一页、读不出字（清楚着是半截钮、半行字，乱）。
/// 糊多少按拉出几成的平方走：幕还没盖过来的那大半程底下那一页近乎清楚，收回时幕一让开它就已经清了，不是最后才一下子变清。
/// 是拉出几成的函数、不是另一段动画，所以逐帧算（`Animatable`）：手指拖着与弹簧走着是同一条线。
private struct PageHaze: ViewModifier, Animatable {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View { content.blur(radius: progress * progress * Self.haze) }

    private static let haze: CGFloat = 20
}

extension EnvironmentValues {
    /// 侧栏底下的天色盖没盖住状态栏：状态栏的字按它压着的那一层给（`NarrowStack`）。
    @Entry fileprivate var sidebarVeils = false
}

private extension View {
    /// `.statusBar` 这个位置 27 起才有。26 上给导航栏的（栏藏着，只剩状态栏跟着它）：拉开、收回侧栏时跟着翻（26.5 模拟器实测）；
    /// 27 上也能用，但启动时侧栏就开着（调试场景 sidebar）那一下它不起作用、留着白字，所以 27 仍给 `.statusBar`。
    @ViewBuilder func statusBarInk(dark: Bool) -> some View {
        if #available(iOS 27, *) { toolbarColorScheme(dark ? .dark : .light, for: .statusBar) } else { toolbarColorScheme(dark ? .dark : .light, for: .navigationBar) }
    }
}

private struct NarrowStack: View {
    let tab: NarrowTab
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.sidebarVeils) private var veiled

    var body: some View {
        let shown = workspace.narrowTab == tab
        NavigationStack(path: Binding(get: { workspace.narrowStack(tab) }, set: { workspace.setNarrowPath($0, on: tab) })) {
            root
                // 要写在导航栈里面：写在栈外不起作用（iOS 27 实测）
                .statusBarInk(dark: statusBarDark)
                .pageActive(workspace.narrowStack(tab).isEmpty)
                .navigationDestination(for: Route.self) { RouteView(route: $0) }
        }
        .pageActive(shown)
        // 换到这一格的同一下它那一摞也换了（从看板点开会话）：摞直接到位，看得见的只有换格那一下，不再叠一段推入
        .transaction(value: shown) { $0.disablesAnimations = true }
    }

    /// 状态栏的字压在什么上就按什么给：Cue 页顶上是天，按那一截天的明暗；侧栏的天色盖过来时是糊开提亮的天色，别的页是页底，都按界面的深浅。
    /// 按天色盖到哪翻（滑过一半），不按侧栏开没开：点右边收回时"开没开"当场就变了，天色还要滑一阵才让开，白字先压在浅色上。
    /// 不留给系统取：它只按这一页顶上取一次（Cue 页白天取白字），盖上来的侧栏不看，侧栏开着时白字压在浅色上（真机截图里的时间）；
    /// 给过值再交还（nil）也回不到按内容取，落成按界面深浅（实测），所以一直明着给。
    /// 几格给的是同一个值（按眼前那一页，不按自己这一格）：几摞导航栈各给各的时，系统留着最后改过的那个，换回 Cue 那格还是上一格的黑字（实测）。
    private var statusBarDark: Bool {
        workspace.mainRoute == .cue && !veiled ? CueSky.period(dark: palette.dark).dimAtTop : palette.dark
    }

    @ViewBuilder private var root: some View {
        // 每格的根页自己画页头（`HeaderHost.page`），不用系统导航栏：左上角拉侧栏的钮三格同一处，Cue 的名牌要从这一排长开
        Group {
            switch tab {
            case .cue: NarrowCue()
            case .progress, .projects: RouteView(route: tab.root).environment(\.headerHost, .page)
            }
        }
        .toolbarVisibility(.hidden, for: .navigationBar)
    }
}

private struct NarrowCue: View {
    @Environment(Workspace.self) private var workspace
    @Environment(ModalHost.self) private var host: ModalHost?
    @Environment(\.palette) private var palette
    @Environment(\.narrowBarClearance) private var barClearance

    var body: some View {
        // 面板长开时、Cue 举着要你定的那几件时都让开：举着时它与那叠卡是同一批会话
        let away = host?.modal?.inPage == true || workspace.cue.face == .hold
        RouteView(route: .cue)
            .environment(\.headerHost, .page)
            .background(palette.desk.ignoresSafeArea())
            .overlay {
                if !DebugHooks.still {
                    SessionSpine(rows: SessionRailRows(workspace.services.sessionFeed.rail, pulse: workspace.pulse, at: workspace.services.speech)) { session in
                        workspace.openSession(session.id, sessionID: session.sessionID)
                    }
                    .safeAreaPadding(.top, CueHeader.height + Bars.contentGap)
                    .safeAreaPadding(.bottom, (barClearance ?? 0) + ComposerMetrics.slot + Spacing.block)
                    .opacity(away ? 0 : 1)
                    .allowsHitTesting(!away)
                    .readerHidden(away)
                    .animation(Motion.fade, value: away)
                }
            }
    }
}
#endif
