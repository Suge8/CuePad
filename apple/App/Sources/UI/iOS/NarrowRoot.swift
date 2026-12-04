#if os(iOS)
import CueStore
import SwiftUI

/// 手机的根：底部几格（`NarrowTab`），每格一摞自己的导航栈，换格各自停在原处。
/// 格与每格那一摞只记在 `NarrowNavigation`，这里把它画出来、把系统导航栈的滑回写回去。
/// 几格的挂载交给系统的 `TabView`（没去过的不建，不在眼前的那几摞从窗口上摘下、读屏也读不到），它自己的底栏藏起来（`RouteView`）：
/// 那条栏定高、必带字。底栏自己画（`NarrowTabBar`，系统的玻璃），各页经 `RouteView` 按它让出底边。
struct NarrowRoot: View {
    @Environment(Workspace.self) private var workspace
    @State private var keyboardUp = false

    var body: some View {
        TabView(selection: Binding(get: { workspace.narrowTab }, set: workspace.turn)) {
            ForEach(NarrowTab.allCases, id: \.self) { tab in
                Tab(value: tab) { NarrowStack(tab: tab) }
            }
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

extension EnvironmentValues {
    /// 手机底栏在每一页底下占的高（键盘起来时为 0）。
    @Entry var narrowBarClearance: CGFloat = 0
}

private struct NarrowStack: View {
    let tab: NarrowTab
    @Environment(Workspace.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrivals = 0
    @State private var from: CGFloat = 0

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
        // 换格：新的一格从它在底栏上的那一侧进来（同分段的翻页，`Motion.Turn`）；系统换格是当场换，旧的那格不留
        .keyframeAnimator(initialValue: 0.0, trigger: arrivals) { [from] stack, shift in
            stack.visualEffect { effect, _ in effect.offset(x: shift).opacity(from == 0 ? 1 : 1 - abs(shift / from)) }
        } keyframes: { _ in
            MoveKeyframe(from)
            SpringKeyframe(0, spring: Motion.Spring.nudge)
        }
        .onChange(of: workspace.narrowTab) { old, new in
            guard new == tab, !reduceMotion else { return }
            from = Motion.Turn.offset(old.rawValue < tab.rawValue ? .trailing : .leading)
            arrivals += 1
        }
    }

    @ViewBuilder private var root: some View {
        switch tab {
        case .cue: NarrowCue().toolbarVisibility(.hidden, for: .navigationBar)
        case .progress, .projects: RouteView(route: tab.root).modifier(NarrowRootBar())
        }
    }
}

/// 底栏：一条浮着的矮玻璃胶囊，只放图形，选中底在几格之间滑。Cue 那一格是它的头像（接力的光点落在这里），右上角是等你的会话数；进展那一格右上角是工作中的数，同 Mac 会话条顶上那两格。
private struct NarrowTabBar: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var slot

    private static let cell = CGSize(width: 64, height: ControlSize.regular.height)
    private static let face = CueAvatar.Size.row.side
    /// 胶囊的下沿探进安全区这么多：贴着安全区上沿摆的话离屏幕底边太远，像悬着（系统的底栏也探进去）
    private static let sink: CGFloat = 10
    static let clearance = cell.height + PaneMetrics.inset * 2 + Spacing.tight - sink

    var body: some View {
        let current = workspace.narrowTab
        let waiting = workspace.services.sessionFeed.rail.waiting.count, moving = workspace.cue.now.tally.moving
        HStack(spacing: 0) {
            cell(.cue, current, title: Text(verbatim: workspace.cue.name), count: waiting, ink: TaskBoard.Column.waiting.countInk(palette), value: waiting > 0 ? Text("\(waiting) 等你") : nil) {
                CueAvatar(workspace.cue.beat, size: .row, plate: false).relaySpot(cue: workspace.mainRoute == .cue ? nil : .entry)
            }
            cell(.progress, current, title: Text("进展"), count: moving, ink: TaskBoard.Column.advancing.countInk(palette), value: moving > 0 ? Text("\(moving) 工作中") : nil) {
                Image(.task)
            }
            cell(.projects, current, title: Text("项目"), count: 0, ink: palette.ink, value: nil) { Image(.projects) }
        }
        .font(Glyph.large)
        .padding(PaneMetrics.inset)
        .glass(in: .capsule, interactive: true)
        .padding(.bottom, -Self.sink)
        .dynamicTypeSize(...FloatingHeaderLayout.largestType)
    }

    private func cell(_ tab: NarrowTab, _ current: NarrowTab, title: Text, count: Int, ink: Color, value: Text?, @ViewBuilder face: () -> some View) -> some View {
        let on = tab == current
        return Button {
            withAnimation(Motion.spatial(Motion.nudge, reduceMotion: reduceMotion)) { on ? workspace.setNarrowPath([], on: tab) : workspace.turn(to: tab) }
        } label: {
            face()
                .foregroundStyle(on ? palette.ink : palette.ink2)
                .frame(width: Self.face, height: Self.face)
                .overlay(alignment: .topTrailing) {
                    if count > 0 {
                        Text(count, format: .number).font(Typography.caption2Bold).foregroundStyle(ink)
                            .fixedSize().alignmentGuide(.trailing) { $0[.leading] }.alignmentGuide(.top) { $0[VerticalAlignment.center] }
                            .transition(.opacity)
                    }
                }
                .frame(width: Self.cell.width, height: Self.cell.height)
                .background { if on { Capsule().fill(palette.selection).matchedGeometryEffect(id: 0, in: slot) } }
                .contentShape(.capsule)
                .animation(Motion.fade, value: on)
                .animation(Motion.fade, value: count > 0)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(title)
        .accessibilityValue(value ?? Text(verbatim: ""))
        .accessibilityAddTraits(on ? .isSelected : [])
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
                .safeAreaPadding(.bottom, barClearance + ComposerMetrics.slot + Spacing.block)
                .opacity(panelOpen ? 0 : 1)
                .allowsHitTesting(!panelOpen)
                .readerHidden(panelOpen)
                .animation(Motion.fade, value: panelOpen)
            }
    }
}
#endif
