#if os(iOS)
import CueStore
import SwiftUI

/// 手机的根：底部几格（`NarrowTab`），每格一摞自己的导航栈，换格各自停在原处；左边藏着侧栏（`NarrowSidebar`），拉出来时这几格留在原处、照常活着（不停、不重读），只是糊开，一片天色（`SidebarVeil`）连同侧栏从左边铺到它上面。
/// 格、每格那一摞与侧栏开没开只记在 `NarrowNavigation`，这里把它画出来、把系统导航栈的滑回与手指的拖动写回去。
/// 去过的几格都挂着、不在眼前的藏起（没去过的不建，读屏读不到藏着的）。底栏自己画（`NarrowTabBar`，系统的玻璃），各页经 `RouteView` 按它让出底边。
/// 换格是当场换（同宽屏会话条换页），动的只有底栏上那块玻璃。
/// 否决过系统的 `TabView`（藏掉它自己的栏）：窗口关掉后 UIKit 还攥着它那一层，连带整棵视图、工作区与资料库不放
/// （iOS 27 模拟器，`leaks --traceTree`：库 ← 工作区 ← 回复框的文本视图 ← UIKit 的待更新集合；换成这样挂就放掉）。
struct NarrowRoot: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.palette) private var palette
    @State private var slide = NarrowSlide()
    @State private var keyboardUp = false
    @State private var firstFrameDrawn = false
    @State private var visited: Set<NarrowTab> = []

    var body: some View {
        let open = workspace.sidebarOpen, progress = slide.progress
        ZStack(alignment: .leading) {
            tabs
                .modifier(PageHaze(progress: progress))
                .overlay {
                    // 天色那一层（`SidebarVeil`）与侧栏是一整张（`NarrowSlide.sheet`），从左边平移进来、收回去，软边一直领在侧栏那一列前面；侧栏压在它上面，没有自己的板。
                    // 否决过整屏原地淡入淡出：收回时底下那一页被整张盖着、等侧栏滑走大半才一下子淡出来，像重新载入了一遍（深色下这层近乎不透，最明显）。
                    // 点侧栏那一列右边空着的地方收回。
                    SidebarVeil(period: CueSky.Period(at: .now, dark: palette.dark), progress: progress)
                        .contentShape(.rect)
                        .onTapGesture { workspace.sidebarOpen = false }
                        .allowsHitTesting(open)
                        .readerHidden(true)
                }
                .readerHidden(open)
            // 藏着的侧栏不进启动的第一帧：真机（17 Pro）冷启动排第一帧要 1.15 秒，它在里面；等第一页上屏再排，划出来时照样已经在。
            // 藏着时先把展开的项目底下的会话读好（`pagePrefetch`）：不然第一次拉出来的那一帧在主线程上读库，起步卡一下、行在滑的半路冒出来
            if open || firstFrameDrawn {
                NarrowSidebar()
                    .visualEffect { effect, proxy in effect.offset(x: NarrowSlide.shift(progress, in: proxy.size.width)) }
                    .allowsHitTesting(progress == 1)
                    .readerHidden(!open)
                    .environment(\.pageActive, open)
                    .environment(\.pagePrefetch, !open)
            }
        }
        .gesture(NarrowPan(slide: slide, workspace: workspace, reduceMotion: reduceMotion))
        .sensoryFeedback(.impact(weight: .light), trigger: open)
        .task {
            await NextFrame.drawn()
            firstFrameDrawn = true
        }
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
                if tab == current || visited.contains(tab) {
                    NarrowStack(tab: tab)
                        .opacity(tab == current ? 1 : 0)
                        .allowsHitTesting(tab == current)
                        .readerHidden(tab != current)
                }
            }
        }
        .onChange(of: current, initial: true) {
            visited.insert(current)
            // 藏起的那一格里不留着键盘
            Self.dropKeyboard()
        }
        .environment(\.narrowBarClearance, keyboardUp ? 0 : NarrowTabBar.clearance)
        .overlay(alignment: .bottom) {
            NarrowTabBar()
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

    private static let haze: CGFloat = 12
}

extension EnvironmentValues {
    /// 手机底栏在每一页底下占的高（键盘起来时为 0）；nil 是不在手机的那几格里（宽屏没有底栏）。
    @Entry var narrowBarClearance: CGFloat?
}

private struct NarrowStack: View {
    let tab: NarrowTab
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        let shown = workspace.narrowTab == tab
        NavigationStack(path: Binding(get: { workspace.narrowStack(tab) }, set: { workspace.setNarrowPath($0, on: tab) })) {
            root
                // 要写在导航栈里面：写在栈外不起作用（iOS 27 实测）
                .toolbarColorScheme(statusBarDark ? .dark : .light, for: .statusBar)
                .environment(\.pageActive, shown && workspace.narrowStack(tab).isEmpty)
                .navigationDestination(for: Route.self) { RouteView(route: $0) }
        }
        .environment(\.pageActive, shown)
        // 换到这一格的同一下它那一摞也换了（从看板点开会话）：摞直接到位，看得见的只有换格那一下，不再叠一段推入
        .transaction(value: shown) { $0.disablesAnimations = true }
    }

    /// 状态栏的字压在什么上就按什么给：Cue 页顶上是天，按那一截天的明暗；侧栏开着时是糊开提亮的天色，别的页是页底，都按界面的深浅。
    /// 不留给系统取：它只按这一页顶上取一次（Cue 页白天取白字），盖上来的侧栏不看，侧栏开着时白字压在浅色上（真机截图里的时间）；
    /// 给过值再交还（nil）也回不到按内容取，落成按界面深浅（实测），所以一直明着给。
    /// 几格给的是同一个值（按眼前那一页，不按自己这一格）：几摞导航栈各给各的时，系统留着最后改过的那个，换回 Cue 那格还是上一格的黑字（实测）。
    private var statusBarDark: Bool {
        workspace.mainRoute == .cue && !workspace.sidebarOpen ? CueSky.Period(at: .now, dark: palette.dark).dimAtTop : palette.dark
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

/// 底栏：几格图形横着铺开、裸放，不装进一条栏里，也不各垫一块玻璃；页的内容在它身后慢慢淡掉（`NarrowFloor`），图形压在那上面。
/// 选中的那格垫一块玻璃（`lens`），换格时它滑过去；按住横着拖，它跟着手指走，松手落在最近的一格。
/// Cue 那一格是它的头像（接力的光点落在这里），右上角是等你的会话数；进展那一格右上角是工作中的数，同 Mac 会话条顶上那两格。
struct NarrowTabBar: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 手指按着时玻璃的中心在哪（这一排自己的坐标）；没按着时为 nil，玻璃停在选中的那格。
    @State private var held: CGFloat?

    private static let lens = CGSize(width: 72, height: 40)
    private static let face = CueAvatar.Size.row.side
    /// 这一排的下沿探进安全区这么多：贴着安全区上沿摆的话离屏幕底边太远，像悬着（系统的底栏也探进去）
    private static let sink: CGFloat = 10
    static let clearance = lens.height + Spacing.tight * 2 - sink
    /// 这一排图形的中线在安全区下沿以上多高：页的内容淡到这里为止（`NarrowFloor`）。
    static let middle = clearance - Spacing.tight - lens.height / 2

    var body: some View {
        let tabs = NarrowTab.allCases
        GeometryReader { geometry in
            let cell = geometry.size.width / CGFloat(tabs.count)
            let lens = held ?? (CGFloat(workspace.narrowTab.rawValue) + 0.5) * cell
            ZStack(alignment: .leading) {
                Capsule().fill(palette.selection).frame(width: Self.lens.width, height: Self.lens.height)
                    .glass(in: .capsule)
                    .scaleEffect(held == nil ? 1 : 1.12)
                    .offset(x: lens - Self.lens.width / 2)
                HStack(spacing: 0) {
                    ForEach(tabs, id: \.self) { face($0).frame(width: cell, height: Self.lens.height) }
                }
            }
            .contentShape(.rect)
            .gesture(scrub(cell: cell, count: tabs.count))
        }
        .frame(height: Self.lens.height)
        .font(Glyph.large)
        .padding(.horizontal, Spacing.section)
        .padding(.bottom, Spacing.tight - Self.sink)
        .dynamicTypeSize(...FloatingHeaderLayout.largestType)
    }

    private func scrub(cell: CGFloat, count: Int) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { drag in
                let x = min(max(drag.location.x, Self.lens.width / 2), cell * CGFloat(count) - Self.lens.width / 2)
                withAnimation(held == nil ? Motion.spatial(Motion.nudge, reduceMotion: reduceMotion) : nil) { held = x }
            }
            .onEnded { drag in
                let tab = NarrowTab(rawValue: min(max(Int(drag.location.x / cell), 0), count - 1)) ?? workspace.narrowTab
                let speed = drag.velocity.width / cell
                withAnimation(Motion.spatial(Motion.nudge(velocity: speed), reduceMotion: reduceMotion)) {
                    held = nil
                    select(tab)
                }
            }
    }

    private func select(_ tab: NarrowTab) {
        if tab == workspace.narrowTab { workspace.setNarrowPath([], on: tab) } else { workspace.turn(to: tab) }
    }

    @ViewBuilder private func face(_ tab: NarrowTab) -> some View {
        let waiting = workspace.services.sessionFeed.rail.waiting.count, moving = workspace.cue.now.tally.moving
        let palette = sky ?? palette
        switch tab {
        case .cue:
            cell(tab, title: Text(verbatim: workspace.cue.name), count: waiting, ink: TaskBoard.Column.waiting.countInk(palette), value: waiting > 0 ? Text("\(waiting) 等你") : nil) {
                CueAvatar(workspace.cue.beat, size: .row, plate: false).relaySpot(cue: workspace.mainRoute == .cue ? nil : .entry)
            }
        case .progress:
            cell(tab, title: Text("进展"), count: moving, ink: TaskBoard.Column.advancing.countInk(palette), value: moving > 0 ? Text("\(moving) 工作中") : nil) { Image(.task) }
        case .projects:
            cell(tab, title: Text("项目"), count: 0, ink: palette.ink, value: nil) { Image(.projects) }
        }
    }

    /// 图形的墨色跟着它压着的底：Cue 的根页是天空，按那一截天的明暗取、不再降一档（天上有网点，淡了读不清）；别的页是页底，用界面的。
    private var sky: Palette? {
        workspace.mainRoute == .cue ? Palette(dark: CueSky.Period(at: .now, dark: palette.dark).dim, highContrast: palette.highContrast) : nil
    }

    private func cell(_ tab: NarrowTab, title: Text, count: Int, ink: Color, value: Text?, @ViewBuilder face: () -> some View) -> some View {
        let on = tab == workspace.narrowTab
        return face()
            .foregroundStyle(sky?.ink ?? (on ? palette.ink : palette.ink2))
            .frame(width: Self.face, height: Self.face)
            .overlay(alignment: .topTrailing) {
                if count > 0 {
                    Text(count, format: .number).font(Typography.caption2Bold).foregroundStyle(ink)
                        .fixedSize().alignmentGuide(.trailing) { $0[.leading] }.alignmentGuide(.top) { $0[VerticalAlignment.center] }
                        .transition(.opacity)
                }
            }
            .frame(width: Self.lens.width, height: Self.lens.height)
            .contentShape(.rect)
            .animation(Motion.fade, value: on)
            .animation(Motion.fade, value: count > 0)
            .accessibilityElement()
            .accessibilityLabel(title)
            .accessibilityValue(value ?? Text(verbatim: ""))
            .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { select(tab) }
            .accessibilityIdentifier("narrow-tab-\(tab)")
    }
}

private struct NarrowCue: View {
    @Environment(Workspace.self) private var workspace
    @Environment(ModalHost.self) private var host: ModalHost?
    @Environment(\.palette) private var palette
    @Environment(\.narrowBarClearance) private var barClearance

    var body: some View {
        let panelOpen = host?.modal?.inPage == true
        RouteView(route: .cue)
            .environment(\.headerHost, .page)
            .background(palette.desk.ignoresSafeArea())
            .overlay {
                SessionRail(data: workspace.services.sessionFeed.rail, form: .phone, pulse: workspace.pulse) { session, _ in
                    workspace.openSession(session.id, sessionID: session.sessionID)
                }
                .safeAreaPadding(.top, CueHeader.height + Bars.contentGap)
                .safeAreaPadding(.bottom, (barClearance ?? 0) + ComposerMetrics.slot + Spacing.block)
                .opacity(panelOpen ? 0 : 1)
                .allowsHitTesting(!panelOpen)
                .readerHidden(panelOpen)
                .animation(Motion.fade, value: panelOpen)
            }
    }
}
#endif
