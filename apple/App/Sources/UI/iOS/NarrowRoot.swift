#if os(iOS)
import CueStore
import SwiftUI

/// 手机的根：底部几格（`NarrowTab`），每格一摞自己的导航栈，换格各自停在原处；左边藏着侧栏（`NarrowSidebar`，同宽屏的会话条），拉出来时这几格留在原处、蒙上毛玻璃，侧栏从左边滑到它上面。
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
                .overlay {
                    // 侧栏拉出来时这几格留在原处、蒙上一层毛玻璃，侧栏的字就压在这层上，没有自己的底。
                    // 拉到一半就蒙满：字滑进来的后半程底下已经是糊的，不和这一页清楚的字叠在一起
                    Rectangle().fill(.thinMaterial).ignoresSafeArea().opacity(min(1, progress * 2))
                        .allowsHitTesting(open)
                        .readerHidden(true)
                }
                .readerHidden(open)
            // 藏着的侧栏不进启动的第一帧：真机（17 Pro）冷启动排第一帧要 1.15 秒，它在里面；等第一页上屏再排，划出来时照样已经在。
            if open || firstFrameDrawn {
                NarrowSidebar()
                    .containerRelativeFrame(.horizontal) { width, _ in NarrowSlide.reach(in: width) }
                    .visualEffect { effect, proxy in effect.offset(x: (progress - 1) * proxy.size.width) }
                    .allowsHitTesting(progress == 1)
                    .readerHidden(!open)
                    .environment(\.pageActive, open)
            }
            // 左上角那颗钮在侧栏开着时留在原处、清楚着（页里的那一颗蒙在毛玻璃底下，这是盖在同一处的一颗）：再点一下收回
            SidebarHead()
                .frame(maxHeight: .infinity, alignment: .top)
                .opacity(progress)
                .allowsHitTesting(open)
                .readerHidden(!open)
        }
        .gesture(NarrowPan(slide: slide, workspace: workspace, reduceMotion: reduceMotion))
        .background { NarrowKeyboard(sidebarOpen: open) }
        .task {
            await NextFrame.drawn()
            firstFrameDrawn = true
        }
        .onChange(of: open, initial: true) { old, open in
            slide.set(open: open, reduceMotion: reduceMotion)
            // 换了一层给读屏：等这一帧把藏起的那层交出去再报，焦点才落到新的一层，不留在藏起的钮上
            if old != open { Task { await NextFrame.drawn(); AccessibilityNotification.ScreenChanged(nil).post() } }
        }
    }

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
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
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

/// 侧栏：宽屏会话条的那几样（等你的会话、项目与它们的会话、底下那排全局的钮），同一套组件；顶上那两格（Cue、进展）在手机是底栏，这里不再放。
/// 没有自己的底：压在蒙了毛玻璃的那一页上，那一页的颜色透上来。底下那排钮浮在列表上，列表从它们的玻璃底下滑过。
private struct NarrowSidebar: View {
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services

    var body: some View {
        RailSessions(data: services.sessionFeed.rail, marked: Set(workspace.shownSessions.compactMap(\.sessionID)), page: workspace.mainRoute) { session, _ in
            workspace.openSession(session.id, sessionID: session.sessionID)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { RailTools().padding(.bottom, Spacing.item) }
        .safeAreaPadding(.top, FloatingHeaderLayout.root + Bars.contentGap)
        .padding(.horizontal, Chrome.gutter)
        .rowContainer(.rect)
    }
}

extension EnvironmentValues {
    /// 手机底栏在每一页底下占的高（键盘起来时为 0）。
    @Entry var narrowBarClearance: CGFloat = 0
}

private struct NarrowStack: View {
    let tab: NarrowTab
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let shown = workspace.narrowTab == tab
        NavigationStack(path: Binding(get: { workspace.narrowStack(tab) }, set: { workspace.setNarrowPath($0, on: tab) })) {
            root
                .environment(\.pageActive, shown && workspace.narrowStack(tab).isEmpty)
                .navigationDestination(for: Route.self) { RouteView(route: $0) }
        }
        .environment(\.pageActive, shown)
        // 换到这一格的同一下它那一摞也换了（从看板点开会话）：摞直接到位，看得见的只有换格那一下，不再叠一段推入
        .transaction(value: shown) { $0.disablesAnimations = true }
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

/// 底栏：几格图形横着铺开、裸放，不装进一条栏里，也不各垫一块玻璃；页的底边在它身后淡进页底的颜色（`RouteView` 的 `NarrowFloor`），图形压在那上面。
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

/// 每一页的底边：底栏那一排的图形是裸放的，页的内容滚到这里淡进页底的颜色，不从图形底下穿过，也不被一条直线切断。
/// 跟着页走（推入、滑回时随页一起动），颜色是这一页自己的底。
struct NarrowFloor: View {
    let color: Color
    let height: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [color.opacity(0), color], startPoint: .top, endPoint: .bottom).frame(height: height / 2)
            color.ignoresSafeArea(edges: .bottom)
        }
        .frame(height: height)
        .allowsHitTesting(false)
        .readerHidden(true)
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
                .safeAreaPadding(.bottom, barClearance + ComposerMetrics.slot + Spacing.block)
                .opacity(panelOpen ? 0 : 1)
                .allowsHitTesting(!panelOpen)
                .readerHidden(panelOpen)
                .animation(Motion.fade, value: panelOpen)
            }
    }
}
#endif
