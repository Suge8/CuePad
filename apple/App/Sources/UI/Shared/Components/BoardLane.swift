import SwiftUI

struct BoardLane: View {
    let targeted: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack {
            if targeted { RoundedRectangle(cornerRadius: Radius.sheet).fill(palette.selection).transition(.opacity) }
        }
        .animation(Motion.fade, value: targeted)
    }
}

/// 三端看板列头上的记任务、新会话与分享都只在这里（手机的总览没有列头，收在页头那一颗菜单里，`BoardAdd`；新会话另外还有会话列表空着时那一颗，`SessionList`）。动作直接调工作区，不经环境交下来：环境里的闭包没法比较，页每更新一次就让读它的列头全部重算。
struct LaneAct {
    let title: LocalizedStringResource
    let icon: AppIcon
    let action: () -> Void

    static func of(_ column: TaskBoard.Column, on board: TaskBoard, in workspace: Workspace, sharing: Binding<DoneDays?>) -> LaneAct? {
        switch column {
        case .todo: return LaneAct(title: "添加任务", icon: .add) { workspace.openNewTask() }
        case .advancing: return LaneAct(title: "新会话", icon: .add) { workspace.openNewSession(in: workspace.scopedProject) }
        case .waiting: return nil
        case .done:
            let days = board.doneDays
            return days.hasDone ? LaneAct(title: "分享", icon: .share) { sharing.wrappedValue = days } : nil
        }
    }
}

/// 一列单独开成一页时（`LanePage`）页头上的钮，同列头上那一颗：待办记一件、进行中开新会话、已完成分享。
struct LaneTools: View {
    let column: TaskBoard.Column
    let board: TaskBoard
    @Environment(Workspace.self) private var workspace
    @State private var shared: DoneDays?

    var body: some View {
        if let act = LaneAct.of(column, on: board, in: workspace, sharing: $shared) {
            Button(act.title, icon: act.icon, action: act.action).help(Text(act.title))
                .panel(item: $shared) { DoneShare(days: $0) }
        }
    }
}

/// 列头里是一颗垫着淡底的圆钮（`cell` 的宽就是它的直径）：光一个"+"字在列头里认不出是钮。
/// Mac 上钮就是这颗圆，悬停的底也只是它——钮比圆宽时悬停的底盖到旁边的数上、高出列头。
/// 手机上命中与排版分开：圆照样只占 `cell` 那么宽的排版，钮本身至少 `ControlSize.target` 宽，居中浮在格上、不占排版——
/// 按命中宽排会把列名挤短（手机横屏四列的待办列头里，英文"To Do"就截成"To…"）。
/// 钮点得到的就是它自己的框：标签上外扩的 contentShape 出了按钮的框不认（实测），所以扩的是钮、不是形状。
struct LaneActButton: View {
    let act: LaneAct
    let cell: CGSize
    @Environment(\.palette) private var palette

    var body: some View {
        #if os(macOS)
        button.frame(height: cell.height)
        #else
        Color.clear.frame(width: cell.width, height: cell.height)
            .overlay { button.frame(width: max(cell.width, ControlSize.target), height: max(cell.height, ControlSize.target)) }
        #endif
    }

    private var button: some View {
        Button(action: act.action) {
            Label(act.title, icon: act.icon).labelStyle(.iconOnly)
                .frame(width: cell.width, height: cell.width)
                .background(palette.fill, in: .circle)
                .pressFace(.circle)
                #if os(iOS)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                #endif
                .contentShape(.interaction, .rect)
        }
        .foregroundStyle(palette.ink)
        .buttonStyle(PressStyle(.button))
        .help(Text(act.title))
    }
}

extension Workspace {
    func openNewSession(in project: UUID? = nil) {
        newSession = SessionStart(project: project ?? currentProject)
    }
}

struct BoardColumnHeader: View {
    let column: TaskBoard.Column
    let board: TaskBoard
    @Environment(\.palette) private var palette
    @Environment(Workspace.self) private var workspace
    @State private var shared: DoneDays?

    private var count: Int { board.count(column) }

    var body: some View {
        let act = LaneAct.of(column, on: board, in: workspace, sharing: $shared)
        let side = TaskMetrics.cardPadding, button = act == nil ? side : Self.edge + Self.act + Spacing.glyph
        return ViewThatFits(in: .horizontal) {
            row.padding(.horizontal, button)
            row.padding(.leading, side).padding(.trailing, button)
        }
        .frame(maxWidth: .infinity)
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(column.title)
        .accessibilityValue("\(count)")
        .accessibilityAddTraits(.isHeader)
        .overlay(alignment: .trailing) {
            if let act { LaneActButton(act: act, cell: CGSize(width: Self.act, height: Self.height)).font(Typography.laneTitle).padding(.trailing, Self.edge) }
        }
        #if os(iOS)
        .dynamicTypeSize(...FloatingHeaderLayout.largestType)
        #endif
        .frame(height: Self.height)
        .glass(in: .capsule)
        .panel(item: $shared) { DoneShare(days: $0) }
    }

    private var row: some View {
        HStack(spacing: 0) {
            Text(column.title).foregroundStyle(column.light ? palette.ink3 : palette.ink2).minimumScaleFactor(0.8)
            Text("\(count)").foregroundStyle(column.countInk(palette)).counting(count).fixedSize()
                .padding(.leading, Spacing.glyph)
        }
        .font(Typography.laneTitle)
    }

    static var height: CGFloat { ControlSize.regular.height }
    #if os(macOS)
    static let act: CGFloat = 24
    #else
    static let act: CGFloat = 32
    #endif
    /// 圆钮离胶囊的上沿、下沿、右沿一样远
    private static var edge: CGFloat { (height - act) / 2 }
}
