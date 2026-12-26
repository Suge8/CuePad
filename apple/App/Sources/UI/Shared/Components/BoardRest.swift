import CueStore
import SwiftUI

/// 今天做完的，一件一行，航迹停在做完那一刻；更早的收成一行，点开才读。
struct BoardDone: View {
    let board: TaskBoard
    @Binding var opened: PreviewOpening?
    @State private var showsEarlier = DebugHooks.showsDone
    /// "更早做完的"展开着时它的列表（`EarlierReading`）；收着时看板只有个数
    @State private var earlier: [TaskBoard.Item]?
    @BoardLifted private var lifted

    var body: some View {
        let empty = board.done.isEmpty && board.earlierCount == 0
        LazyVStack(alignment: .leading, spacing: 0) {
            if !empty || lifted {
                BoardSectionTitle(column: .done) { if !empty { BoardArchive() } }
                ForEach(board.done) { BoardDoneRow(item: $0, opened: $opened) }
                if empty { BoardEmpty("拖到这里就是做完了") }
                if board.earlierCount > 0 {
                    BoardEarlier(count: board.earlierCount, open: showsEarlier) { withAnimation(Motion.nudge) { showsEarlier.toggle() } }
                    if showsEarlier { ForEach(earlier ?? []) { BoardDoneRow(item: $0, opened: $opened) } }
                }
            }
        }
        .background { if showsEarlier { EarlierReading(items: $earlier) } }
        .boardArea(.done, on: board)
    }
}

private struct BoardDoneRow: View {
    let item: TaskBoard.Item
    @Binding var opened: PreviewOpening?
    @Environment(\.palette) private var palette

    var body: some View {
        let group = item.id.uuidString
        BoardTaskRow(item: item, column: .done, look: item.shot.map { shot in { opened = BoardShot.opening(shot, group: group) } }) { name, _ in
            HStack(spacing: Spacing.item) {
                BoardName(item: item, title: name.title, ink: palette.ink2)
                Spacer(minLength: Spacing.item)
                if let shot = item.shot { BoardShot(shot: shot, group: group) { opened = $0 } }
                if let done = item.task.completedAt { LiveText(style: SessionClock.ago(done).live(.span)) { [ink = palette.ink3] in Text($0).foregroundStyle(ink) }.fixedSize() }
            }
            .font(Typography.secondary)
            .trailed(made: item.task)
        }
        .boardCard(item, in: .done, session: nil)
    }
}

/// 还没开工的，一件一行；按住能拖着排先后，拖到"进行中"就开工。
struct BoardTodo: View {
    let board: TaskBoard
    @BoardLifted private var lifted
    @Environment(\.boardMoves) private var moves

    private enum Cell: Identifiable {
        case card(TaskBoard.Item)
        case well(CGFloat)

        private static let well = UUID()

        var id: UUID {
            switch self {
            case .card(let item): item.id
            case .well: Self.well
            }
        }
    }

    private var cells: [Cell] {
        guard let making = moves?.making else { return board.todo.map(Cell.card) }
        let home = board.todo.firstIndex { $0.id == making.task }
        var cells = board.todo.filter { $0.id != making.task }.map(Cell.card)
        let index = home.map { making.slot <= $0 ? making.slot : making.slot - 1 } ?? making.slot
        cells.insert(home.map { .card(board.todo[$0]) } ?? .well(moves?.held?.size.height ?? 0), at: min(index, cells.count))
        return cells
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if !board.todo.isEmpty || lifted {
                BoardSectionTitle(column: .todo, count: board.todo.count)
                ForEach(cells) { cell in
                    switch cell {
                    case .card(let item): BoardTodoRow(item: item)
                    case .well(let height): BoardWell().frame(height: height).boardFlight(.well, in: .todo)
                    }
                }
                if board.todo.isEmpty { BoardEmpty("放回待办") }
            }
        }
        .animation(Motion.nudge, value: moves?.making)
        .boardArea(.todo, on: board)
    }
}

struct BoardTodoRow: View {
    let item: TaskBoard.Item
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        BoardTaskRow(item: item, column: .todo) { name, struck in
            HStack(spacing: Spacing.item) {
                BoardName(item: item, title: name.title, struck: struck, ink: palette.ink2)
                Spacer(minLength: Spacing.item)
                if let steps = item.steps { Text(verbatim: "\(steps.done)/\(steps.total)").foregroundStyle(palette.ink3).fixedSize() }
                #if os(iOS)
                if let next = workspace.next(for: item, shown: nil), next.starts { TaskNextMark(next: next) }
                #endif
            }
            .font(Typography.secondary)
        }
        .boardCard(item, in: .todo, session: item.agent?.state)
    }
}

/// 做完的、待办的名字：不抢眼，常规的粗细，前面是它的项目。
private struct BoardName: View {
    let item: TaskBoard.Item
    let title: String
    var struck = false
    let ink: Color
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
            BoardGlyph(project: item.task.projectID).padding(.leading, -ProjectGlyph.margin / 2)
            if item.task.isPinned { BoardPin() }
            Text(verbatim: title.textGlyphs).font(Typography.body).strikethrough(struck, color: palette.ink3).foregroundStyle(struck ? palette.ink3 : ink).lineLimit(1)
        }
    }
}

private struct BoardArchive: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let scope = workspace.catalog?.project(workspace.scopedProject)?.shownName
        Button(scope.map { "归档「\($0)」做完的（置顶的留着）" } ?? "全部归档做完的（置顶的留着）", icon: .archive) {
            workspace.attempt { try await workspace.archiveCompletedTasks() }
        }
        .labelStyle(.iconOnly).buttonStyle(ControlButtonStyle(kind: .icon, size: .compact))
        .help(Text(scope.map { "归档「\($0)」做完的（置顶的留着）" } ?? "全部归档做完的（置顶的留着）"))
        // 钮比字高、比图形宽：不把标题这一行撑开，图形的右缘与底下各行的时间对齐
        .frame(height: 0).padding(.trailing, (Chrome.icon - ControlSize.target) / 2)
    }
}

private struct BoardEarlier: View {
    let count: Int
    let open: Bool
    let toggle: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: Spacing.tight) {
                Text("更早做完的 \(count)")
                Chevron(.forward).rotationEffect(.degrees(open ? 90 : 0))
            }
            .font(Typography.secondary).foregroundStyle(palette.ink3)
            .frame(maxWidth: .infinity, minHeight: BoardMetrics.row, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(RowStyle())
        .accessibilityValue(open ? "已展开" : "已折叠")
    }
}

/// 拖着一件时，空着的那一段露出来的落点。
struct BoardEmpty: View {
    let text: LocalizedStringResource
    @Environment(\.palette) private var palette

    init(_ text: LocalizedStringResource) { self.text = text }

    var body: some View {
        Text(text).font(Typography.secondary).foregroundStyle(palette.ink3)
            .frame(maxWidth: .infinity, minHeight: 64).background { BoardWell() }.padding(.vertical, Spacing.tight)
    }
}

/// "更早做完的"展开着时才读它的列表，收起就放掉。第一份在后台读、到了淡入：
/// 真实库里几百件要几十毫秒，不压在点开那一下的主线程上。
private struct EarlierReading: View {
    @Binding var items: [TaskBoard.Item]?
    @Environment(AppServices.self) private var services
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let scope = workspace.scopedProject
        Color.clear
            .observing(services.store, id: scope, into: $items, animation: Motion.fade, waits: true, onError: workspace.fail) {
                try TaskBoard.earlierItems(from: $0, in: scope)
            }
            .onDisappear { items = nil }
    }
}
