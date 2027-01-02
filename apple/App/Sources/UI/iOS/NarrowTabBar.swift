#if os(iOS)
import CueStore
import SwiftUI

/// 底栏：几格图形横着铺开、裸放，不装进一条栏里，也不各垫一块玻璃；页的内容在它身后慢慢淡掉（`NarrowFloor`），图形压在那上面。
/// 选中的那格垫一块玻璃（`lens`），换格时它滑过去；按住横着拖，它跟着手指走，松手落在最近的一格。
/// Cue 那一格是它静止的图形（会动的它只在页上有一只；接力的光点落在这里），右上角是等你的会话数；进展那一格右上角是工作中的数，同 Mac 会话条顶上那两格。
struct NarrowTabBar: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    /// 手指按着时玻璃的中心在哪（这一排自己的坐标）；没按着时为 nil，玻璃停在选中的那格。
    @State private var held: CGFloat?
    /// 手指还按没按着。松手时玻璃带着手的速度落到那一格（`scrub`）；手势被系统拿走（从底栏上划回主屏、来电）时没有松手那一下，
    /// 看它归位：只在松手时清 `held` 的那版，被拿走后玻璃停在半路、放大着不回来。
    @GestureState private var pressed = false

    private static let lens = CGSize(width: 72, height: 40)
    private static let face: CGFloat = 32
    /// 这一排的下沿探进安全区这么多：贴着安全区上沿摆的话离屏幕底边太远，像悬着（系统的底栏也探进去）
    private static let sink: CGFloat = 10
    static let clearance = lens.height + Spacing.tight * 2 - sink

    /// 眼前这一页把自己的画铺到了底栏后面（空看板的云海、没有待办的那一页天，`PagePicture`）。
    private var overPicture: Bool { workspace.pictures[workspace.mainRoute]?.contains(.floor) == true }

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
            .onChange(of: pressed) {
                if !pressed, held != nil { withAnimation(Motion.nudge) { held = nil } }
            }
        }
        .frame(height: Self.lens.height)
        .font(Glyph.large)
        .padding(.horizontal, Spacing.section)
        .padding(.bottom, Spacing.tight - Self.sink)
        .dynamicTypeSize(...FloatingHeaderLayout.largestType)
    }

    private func scrub(cell: CGFloat, count: Int) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($pressed) { _, pressed, _ in pressed = true }
            .onChanged { drag in
                let x = min(max(drag.location.x, Self.lens.width / 2), cell * CGFloat(count) - Self.lens.width / 2)
                withAnimation(held == nil ? Motion.nudge : nil) { held = x }
            }
            .onEnded { drag in
                let tab = NarrowTab(rawValue: min(max(Int(drag.location.x / cell), 0), count - 1)) ?? workspace.narrowTab
                let speed = drag.velocity.width / cell
                withAnimation(Motion.nudge(velocity: speed)) {
                    held = nil
                    select(tab)
                }
            }
    }

    private func select(_ tab: NarrowTab) {
        if tab == workspace.narrowTab { workspace.setNarrowPath([], on: tab) } else { workspace.turn(to: tab) }
    }

    @ViewBuilder private func face(_ tab: NarrowTab) -> some View {
        let waiting = workspace.lineup.rail.waitingCount, moving = workspace.lineup.moving
        switch tab {
        case .cue:
            cell(tab, title: Text(verbatim: workspace.cue.name), count: waiting, column: .waiting, value: waiting > 0 ? Text("\(waiting) 等你") : nil) {
                Image(.cue).relaySpot(cue: workspace.mainRoute == .cue ? nil : .entry)
            }
        case .progress:
            cell(tab, title: Text("进展"), count: moving, column: .advancing, value: moving > 0 ? Text("\(moving) 工作中") : nil) { Image(.task) }
        case .projects:
            cell(tab, title: Text("项目"), count: 0, column: nil, value: nil) { Image(.projects) }
        }
    }

    /// 图形的墨色跟着它压着的底：Cue 的根页是天空、空看板与没有待办时是云海，按压着的那一截的明暗取、不再降一档（上面有颗粒，淡了读不清）；别的页是页底，用界面的。
    private var sky: Palette? {
        let period = CueSky.period(dark: palette.dark)
        let dim: Bool? = workspace.mainRoute == .cue ? period.dim : overPicture ? period.cloudsDim : nil
        return dim.map { Palette(dark: $0, highContrast: palette.highContrast) }
    }

    /// 一格的墨按它压着的那一层取：选中的那格压在玻璃上，玻璃是界面的；没选中的裸放在页上，Cue 的根页是天。
    /// 角标在页底上带它那一栏的颜色；在天上用图形的墨：带色的小字压在天上读不出（白天的天是亮蓝，"工作中"的蓝角标几乎看不见）。
    private func cell(_ tab: NarrowTab, title: Text, count: Int, column: TaskBoard.Column?, value: Text?, @ViewBuilder face: () -> some View) -> some View {
        let on = tab == workspace.narrowTab
        let onSky = on ? nil : sky
        let ink = onSky?.ink ?? column?.countInk(palette) ?? palette.ink
        return face()
            .foregroundStyle(onSky?.ink ?? (on ? palette.ink : palette.ink2))
            .frame(width: Self.face, height: Self.face)
            .overlay(alignment: .topTrailing) {
                if count > 0 {
                    Text(count, format: .number).font(Typography.caption2Bold).foregroundStyle(ink)
                        .dynamicTypeSize(...DynamicTypeSize.large)
                        .fixedSize().alignmentGuide(.trailing) { $0[.leading] }.alignmentGuide(.top) { $0[VerticalAlignment.center] }
                        .transition(.opacity)
                }
            }
            .frame(width: Self.lens.width, height: Self.lens.height)
            .contentShape(.rect)
            .animation(Motion.fade, value: on)
            // 第一张卡来时换回页底的墨：底栏后面的云是被页底那层淡出盖掉的（`RouteView` 里同一个 `Motion.fade`），墨跟它一起换
            .animation(Motion.fade, value: overPicture)
            .animation(Motion.fade, value: count > 0)
            .accessibilityElement()
            .accessibilityLabel(title)
            .accessibilityValue(value ?? Text(verbatim: ""))
            .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { select(tab) }
            .accessibilityIdentifier("narrow-tab-\(tab)")
    }
}

/// 手机底栏露没露着（键盘起来时盖住了），它连同屏幕底边占多高。环境里放的是这一份、一直不换，露没露着由读它的几处自己跟：
/// 直接把真假放进环境的话，收一次键盘整棵树的文字、按钮、玻璃都要重查一遍。
@Observable final class NarrowBar {
    private(set) var up = true
    /// 键盘不在时，页底那一截安全区（`NarrowBarRoom` 加上屏幕自己的）；没量到是 nil
    private(set) var floor: CGFloat?

    nonisolated struct Room: Equatable {
        /// 键盘占没占着
        let covered: Bool
        let inset: CGFloat
    }

    func take(_ room: Room) {
        if up == room.covered { up = !room.covered }
        let floor = room.inset + NarrowTabBar.clearance
        if self.floor != floor { self.floor = floor }
    }
}

extension EnvironmentValues {
    /// nil 是不在手机的那几格里（宽屏没有底栏）。占的高在安全区里（`NarrowBarRoom`）。
    @Entry var narrowBar: NarrowBar?
}
#endif
