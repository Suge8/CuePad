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

/// 三端看板列头上的记任务与新会话都只在这里（手机的总览没有列头，收在页头那一颗菜单里，`BoardAdd`；新会话另外还有会话列表空着时那一颗，`SessionList`）。动作直接调工作区，不经环境交下来：环境里的闭包没法比较，页每更新一次就让读它的列头全部重算。
struct LaneAdd {
    let title: LocalizedStringResource
    var icon = Icon.add
    let action: () -> Void

    static func of(_ column: TaskBoard.Column, in workspace: Workspace) -> LaneAdd? {
        switch column {
        case .todo: LaneAdd(title: "添加任务") { workspace.openNewTask() }
        case .advancing: LaneAdd(title: "新会话") { workspace.openNewSession(in: workspace.scopedProject) }
        case .waiting, .done: nil
        }
    }

    static func archive(in workspace: Workspace) -> LaneAdd {
        let scope = workspace.catalog?.project(workspace.scopedProject)?.shownName
        return LaneAdd(title: scope.map { "归档「\($0)」做完的（置顶的留着）" } ?? "全部归档做完的（置顶的留着）", icon: .archive) {
            workspace.attempt { try await workspace.archiveCompletedTasks() }
        }
    }
}

/// 一列单独开成一页时（`LanePage`）页头上的钮，同列头上那一颗：待办记一件、进行中开新会话、做完的归档。
struct LaneTools: View {
    let column: TaskBoard.Column
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services

    var body: some View {
        let board = services.sessionFeed.board.only(workspace.scopedProject)
        if let add = board.archives(column) ? .archive(in: workspace) : LaneAdd.of(column, in: workspace) {
            Button(add.title, icon: add.icon, action: add.action).help(Text(add.title))
        }
    }
}

/// 列头里是一颗垫着淡底的圆钮（`cell` 的宽就是它的直径）：光一个"+"字在列头里认不出是钮。
/// Mac 上钮就是这颗圆，悬停的底也只是它——钮比圆宽时悬停的底盖到旁边的数上、高出列头。
/// 手机上命中与排版分开：圆照样只占 `cell` 那么宽的排版，钮本身至少 `ControlSize.target` 宽，居中浮在格上、不占排版——
/// 按命中宽排会把列名挤短（手机横屏四列的待办列头里，英文"To Do"就截成"To…"）。
/// 钮点得到的就是它自己的框：标签上外扩的 contentShape 出了按钮的框不认（实测），所以扩的是钮、不是形状。
struct LaneAddButton: View {
    let add: LaneAdd
    var cell: CGSize?
    @Environment(\.palette) private var palette

    init(_ add: LaneAdd, cell: CGSize? = nil) {
        self.add = add
        self.cell = cell
    }

    var body: some View {
        if let cell {
            #if os(macOS)
            button(disc: cell.width).frame(height: cell.height)
            #else
            Color.clear.frame(width: cell.width, height: cell.height)
                .overlay { button(disc: cell.width).frame(width: max(cell.width, ControlSize.target), height: max(cell.height, ControlSize.target)) }
            #endif
        } else {
            button(disc: nil)
        }
    }

    private func button(disc: CGFloat?) -> some View {
        Button(action: add.action) {
            if let disc {
                Label(add.title, icon: add.icon).labelStyle(.iconOnly)
                    .frame(width: disc, height: disc)
                    .background(palette.fill, in: .circle)
                    #if os(iOS)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    #endif
                    .contentShape(.rect)
            } else {
                Label(add.title, icon: add.icon).labelStyle(.iconOnly).contentShape(.rect)
            }
        }
        .foregroundStyle(add.icon != .add ? palette.ink3 : disc == nil ? palette.signature : palette.ink)
        .buttonStyle(PressStyle(disc == nil ? .inline : .button))
        .help(Text(add.title))
    }
}

extension Workspace {
    func openNewSession(in project: UUID? = nil) {
        newSession = SessionStart(project: project ?? currentProject)
    }
}

struct BoardColumnHeader: View {
    let column: TaskBoard.Column
    let count: Int
    var archives = false
    /// 名字前那个记号画不画：挨着项目范围那颗钮时不画（`BoardColumns.scoped`），两个三道杠并排认不出谁是谁。
    var marked = true
    @State private var wins = 0
    @State private var drawn: CGFloat = 1
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let add = archives ? .archive(in: workspace) : LaneAdd.of(column, in: workspace)
        let side = TaskMetrics.cardPadding, button = add == nil ? side : Self.edge + Self.add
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
            if let add { LaneAddButton(add, cell: CGSize(width: Self.add, height: Self.height)).font(Typography.laneTitle).padding(.trailing, Self.edge) }
        }
        #if os(iOS)
        .dynamicTypeSize(...FloatingHeaderLayout.largestType)
        #endif
        .frame(height: Self.height)
        .glass(in: .capsule)
        .onChange(of: count) { old, new in if column == .done, new == old + 1, !reduceMotion { wins += 1 } }
        .task(id: wins) {
            guard wins > 0 else { return }
            drawn = 0
            guard (try? await Task.sleep(for: Motion.Write.delay)) != nil else { return }
            withAnimation(Motion.Write.stroke) { drawn = 1 }
        }
    }

    private var row: some View {
        HStack(spacing: 0) {
            if marked { BoardLaneMark(column: column, size: Self.mark, drawn: drawn).padding(.trailing, Spacing.glyph) }
            Text(column.title).foregroundStyle(column.light ? palette.ink3 : palette.ink2).minimumScaleFactor(0.8)
            Text("\(count)").foregroundStyle(column.countInk(palette)).counting(count).fixedSize()
                .padding(.leading, Spacing.glyph)
        }
        .font(Typography.laneTitle)
    }

    static var height: CGFloat { ControlSize.regular.height }
    #if os(macOS)
    private static let mark: CGFloat = 16
    static let add: CGFloat = 24
    #else
    private static let mark: CGFloat = 20
    static let add: CGFloat = 32
    #endif
    /// 圆钮离胶囊的上沿、下沿、右沿一样远
    private static var edge: CGFloat { (height - add) / 2 }
}

struct BoardLaneMark: View {
    let column: TaskBoard.Column
    var size: CGFloat = 16
    var drawn: CGFloat = 1
    @Environment(\.palette) private var palette

    var body: some View {
        LaneGlyph(column: column)
            .trim(from: 0, to: drawn)
            .stroke(column.mark(palette), style: StrokeStyle(lineWidth: size * InkStateGeometry.heartbeatStrokeRatio, lineCap: .round, lineJoin: .round))
            .overlay {
                if column == .waiting {
                    let rect = CGRect(x: 0, y: 0, width: size, height: size)
                    let dot = InkStateGeometry.questionDot(in: rect)
                    Circle().fill(column.mark(palette)).frame(width: dot.width, height: dot.height)
                        .position(x: dot.midX, y: dot.midY)
                }
            }
            .frame(width: size, height: size)
    }
}

nonisolated private struct LaneGlyph: Shape {
    let column: TaskBoard.Column
    static let grid: CGFloat = 16
    func path(in rect: CGRect) -> Path {
        switch column {
        case .advancing: return Path(InkStateGeometry.heartbeat(in: rect))
        case .waiting: return Path(InkStateGeometry.question(in: rect))
        case .done: return Path(InkStateGeometry.check(in: rect))
        case .todo: break
        }
        var path = Path()
        func line(_ points: [(CGFloat, CGFloat)]) {
            path.move(to: CGPoint(x: points[0].0, y: points[0].1))
            for point in points.dropFirst() { path.addLine(to: CGPoint(x: point.0, y: point.1)) }
        }
        line([(3.2, 4.5), (12.8, 4.5)])
        line([(3.2, 8), (12.8, 8)])
        line([(3.2, 11.5), (9.6, 11.5)])
        let scale = min(rect.width, rect.height) / Self.grid
        return path.applying(CGAffineTransform(scaleX: scale, y: scale).translatedBy(x: rect.minX / scale, y: rect.minY / scale))
    }
}

extension TaskBoard.Column {
    func mark(_ palette: Palette) -> Color {
        switch self {
        case .todo: palette.ink2
        case .advancing: palette.signature
        case .waiting: palette.waiting
        case .done: palette.replied
        }
    }
}
