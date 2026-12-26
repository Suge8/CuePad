#if os(macOS)
import CueStore
import SwiftUI

/// 收起时也一直挂着（`CueDock` 只是藏起它），`pageActive` 为假时暂停订阅与实时状态、不算在看 Cue。
/// 它嵌在自己的托管视图里（`WideColumnHost`）：在窗口的托管视图里时 Cue 页的滚动区伸到标题栏底下，系统在那一截盖上滚动边缘效果、栏头看不见（`ColumnHostingView`）。
struct CueColumn: View {
    let fits: Bool

    var body: some View {
        CuePage()
            .safeAreaPadding(.top, CueTitle.band)
            .environment(\.chatCeiling, CueTitle.band / 2)
            .overlay(alignment: .top) { CueTitle(fits: fits) }
            .cuePanel()
            .ignoresSafeArea(.container, edges: .top)
    }
}

struct CueTitle: View {
    let fits: Bool
    @Environment(Workspace.self) private var workspace
    @PageActive private var active
    @State private var open = DebugHooks.cuePanel
    @State private var brain: AgentModelChoice?

    /// 让给页头的那一截：玻璃在正中，上下各留一道缝。对话滚到玻璃的中线为止（`chatCeiling`）
    static let band: CGFloat = 64

    var body: some View {
        let holding = workspace.cue.face == .hold && !open
        VStack(spacing: 0) {
            opener { CuePlate(card: open, style: .column, reserve: open ? 0 : Self.fold, opens: open ? nil : false) }.allowsHitTesting(!open)
            if open {
                CueNowPanel(brain: brain, close: { toggle(to: false) }).transition(.opacity)
            }
        }
        .frame(width: width)
        .fixedSize(horizontal: false, vertical: true)
        .clipShape(Self.shape)
        // 举着时名牌连玻璃一起透明，让给那一句；不换成没有玻璃的一档：平台的玻璃每换一次面都要拆掉、重建一块
        .glass(in: Self.shape, depth: open ? .thick : .thin)
        .turns(!holding)
        .overlay(alignment: .top) { opener { CueHoldTitle().frame(height: PlateStyle.column.height) }.turns(holding) }
        .grownInPlace(isPresented: $open) { toggle(to: false) }
        .animation(workspace.cue.turning, value: workspace.cue.face)
        .overlay(alignment: .topTrailing) {
            if !open {
                Button("收起右栏", icon: .rightColumn) { workspace.hideCue(fits: fits) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(ControlButtonStyle(kind: .icon))
                    .padding(.trailing, Spacing.item)
                    .frame(height: PlateStyle.column.height)
                    .help("收起右栏（⌃⌘I）")
                    .skyInked(holding)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, Spacing.page)
        .padding(.top, (Self.band - PlateStyle.column.height) / 2)
        .frame(maxWidth: .infinity)
        .frame(height: Self.band, alignment: .top)
        .windowDragArea()
        .observingCueBrain(into: $brain)
        .onChange(of: active) { if !active { open = false } }
        .debugExposesCuePanel { toggle() }
    }

    private func opener(@ViewBuilder _ label: () -> some View) -> some View {
        Button { toggle() } label: { label().frame(width: width).pressFace(Self.shape) }
            .buttonStyle(PressStyle(.button))
            .help(open ? "" : "换模型，看它刚记下的，去记忆、定时与设置")
            .accessibilityAddTraits(.isHeader)
            .accessibilityHint(open ? "收起" : "换模型，看它刚记下的，去记忆与设置")
    }

    private func toggle(to value: Bool? = nil) {
        let next = value ?? !open
        guard next != open else { return }
        withAnimation(Motion.nudge) { open = next }
    }

    /// Mac 的按钮按标签的理想宽排，不把给的宽传下去，所以给定宽：收着是名牌的宽；长开时离板的两边与上沿同样一小圈（板里再留整道页边的话，右栏里第四项数字放不下）。
    private var width: CGFloat? { open ? WideMetrics.cue - 2 * CuePanel.float - 2 * Spacing.item : PlateStyle.column.width }
    private static let fold = ControlMetrics.height
    private static let shape = RoundedRectangle(cornerRadius: PlateStyle.column.height / 2)
}

#endif
