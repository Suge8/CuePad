import CueStore
import SwiftUI

struct BoardColumn: View {
    let column: TaskBoard.Column
    let board: TaskBoard
    let earlier: Binding<Bool>
    /// 列头画不画：单独开成一页时（`LanePage`）页头就是它的头。
    var headed = true
    /// 列头前面让出多少（`BoardColumns.scoped`）
    var headLead: CGFloat = 0
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.boardMoves) private var moves
    @Environment(\.boardBlank) private var blank
    @State private var opened: PreviewOpening?
    /// "更早做完的"展开着时它的列表（`EarlierReading`）；收着时看板只有个数
    @State private var earlierItems: [TaskBoard.Item]?

    var body: some View {
        lane
            .animation(Motion.spatial(Motion.nudge, reduceMotion: reduceMotion), value: column == .todo ? moves?.making : nil)
            .boardArea(column, on: board, face: face)
            .boardLift(board.draggables(column), on: board, face: face)
            .modifier(ShotPresenter(column: column, opened: $opened))
            .background { if column == .done && earlier.wrappedValue { EarlierReading(items: $earlierItems) } }
            .zIndex(moves?.lands(in: board.flights(column)) == true ? 1 : 0)
    }

    @ViewBuilder private var lane: some View {
        let scroll = ScrollView { cards }
            .scrollBounceBehavior(.basedOnSize)
            .scrollClipDisabled()
            .modifier(LaneAnchor(column))
            .boardLane(column)
        if headed {
            #if os(macOS)
            scroll
                .safeAreaPadding(.top, Chrome.band + Bars.contentGap)
                .overlay(alignment: .top) { header.frame(height: Chrome.band) }
                .background { BoardLane(targeted: lit).padding(.top, Chrome.band + Bars.contentGap).padding(.bottom, BoardCardMetrics.inset) }
            #else
            scroll
                .safeAreaPadding(.top, BoardColumnHeader.height + BoardCardMetrics.inset)
                .overlay(alignment: .top) { header.padding(.top, BoardCardMetrics.inset) }
                .background { BoardLane(targeted: lit) }
            #endif
        } else {
            scroll
        }
    }

    private var header: some View {
        BoardColumnHeader(column: column, count: board.count(column), archives: board.archives(column), marked: headLead == 0)
            .padding(.leading, headLead).padding(.horizontal, BoardCardMetrics.inset)
    }

    private var lit: Bool { moves?.over == column }

    private enum TodoCell: Identifiable {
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

    private var todoCells: [TodoCell] {
        guard let making = moves?.making else { return board.todo.map(TodoCell.card) }
        let home = board.todo.firstIndex { $0.id == making.task }
        var cells = board.todo.filter { $0.id != making.task }.map(TodoCell.card)
        let index = home.map { making.slot <= $0 ? making.slot : making.slot - 1 } ?? making.slot
        cells.insert(home.map { .card(board.todo[$0]) } ?? .well(moves?.held?.size.height ?? 0), at: min(index, cells.count))
        return cells
    }

    private var cards: some View {
        LazyVStack(alignment: .leading, spacing: BoardCardMetrics.gap) { content }
            .scrollTargetLayout()
            .padding(.horizontal, BoardCardMetrics.inset).padding(.vertical, BoardCardMetrics.inset).padding(.bottom, Spacing.section)
    }

    @ViewBuilder private var content: some View {
        switch column {
        case .todo:
            ForEach(todoCells) { cell in
                switch cell {
                case .card(let item): card(item).boardDraggable(.task(item.id), flight: item.flight, session: item.agent?.state.sessionID)
                case .well(let height): BoardWell().frame(height: height).boardFlight(.well)
                }
            }
            if board.todo.isEmpty { empty("没有待办") }
        case .advancing:
            // 一个 ForEach 排完各档：卡换档是同一串里换位（让位），不是这一档删一张、那一档添一张（同一个飞行身份一删一添会从栈顶飞过来）
            ForEach(AdvancingSlot.slots(workspace.byAttention(board.advancing))) { slot in
                switch slot {
                case .gap:
                    Color.clear.frame(height: 0)
                case .work(let work, let moves):
                    card(work.item, flight: work.id, moves: moves).boardDraggable(.task(work.item.id), flight: work.id, session: work.item.agent?.state.sessionID)
                }
            }
            if board.advancing.isEmpty { empty("拖一件待办到这里开始") }
        case .waiting:
            if let off = board.unreachable(at: workspace.services.speech) {
                Text(off).font(Typography.meta).foregroundStyle(palette.ink3).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Spacing.tight).transition(.opacity)
            }
            ForEach(board.held) { held in
                let session = held.session.sessionID
                waitFace(held).boardFlight(held.id).benchSpot(held.id)
                    .boardDraggable(.task(held.item.id), flight: held.id, session: session)
            }
            if board.count(.waiting) == 0 { empty("没有等你的事") }
        case .done:
            ForEach(board.done) { card($0) }
            if board.done.isEmpty && board.earlierCount == 0 { empty("今天还没做完的") }
            if board.earlierCount > 0 {
                if earlier.wrappedValue { earlierToggle } else { BoardPile(count: board.earlierCount, action: toggleEarlier) }
            }
            if earlier.wrappedValue { ForEach(earlierItems ?? []) { card($0) } }
        }
    }

    private func card(_ item: TaskBoard.Item, flight: TaskBoard.Flight? = nil, moves: Bool = false) -> some View {
        taskFace(item, in: column, moves: moves).boardFlight(flight ?? item.flight).benchSpot(item.id)
    }

    private func taskFace(_ item: TaskBoard.Item, in column: TaskBoard.Column, moves: Bool) -> some View {
        BoardTaskCard(item: item, column: column, project: glyph(item.project), moves: moves, opened: $opened).boardDim(project: item.task.projectID)
    }

    private func waitFace(_ held: TaskBoard.Held) -> some View {
        BoardWaitCard(held: held, project: glyph(workspace.catalog?.project(held.project)))
    }

    private func face(_ flight: TaskBoard.Flight) -> AnyView? {
        if let item = board.todo.first(where: { $0.flight == flight }) { return AnyView(taskFace(item, in: .todo, moves: false)) }
        if let work = board.advancing.first(where: { $0.id == flight }) {
            return AnyView(taskFace(work.item, in: .advancing, moves: false))
        }
        return board.held.first { $0.id == flight }.map { AnyView(waitFace($0)) }
    }

    private func glyph(_ project: Project?) -> Project? { workspace.scopedProject == nil ? project : nil }

    /// 空列只写一句现状：加一件的入口是列头那颗加号（`LaneAdd`），这里不再放第二个。
    @ViewBuilder private func empty(_ text: LocalizedStringResource) -> some View {
        if !blank {
            Text(verbatim: String(localized: text)).font(Typography.secondary).foregroundStyle(palette.ink3).multilineTextAlignment(.center)
                .padding(.horizontal, BoardCardMetrics.inset)
                .frame(maxWidth: .infinity, minHeight: 64)
                .background(RoundedRectangle(cornerRadius: Radius.card).strokeBorder(palette.hair, style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
        }
    }

    private func toggleEarlier() {
        withAnimation(Motion.spatial(Motion.nudge, reduceMotion: reduceMotion)) { earlier.wrappedValue.toggle() }
    }

    private var earlierToggle: some View {
        HStack(spacing: Spacing.group) {
            Button(action: toggleEarlier) {
                HStack(spacing: Spacing.tight) {
                    Text("更早做完的 \(board.earlierCount)")
                    Chevron(.forward).rotationEffect(.degrees(earlier.wrappedValue ? 90 : 0))
                }
                .frame(minHeight: TaskMetrics.chipTarget).contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .accessibilityValue(earlier.wrappedValue ? "已展开" : "已折叠")
            Spacer(minLength: 0)
        }
        .font(Typography.meta).foregroundStyle(palette.ink3)
        .padding(.horizontal, Spacing.tight)
    }
}

extension TaskBoard {
    /// 这一列有没有能归档的：列头、单独那一页的页头上那颗归档钮随它出没。
    func archives(_ column: Column) -> Bool { column == .done && !(done.isEmpty && earlierCount == 0) }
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

private struct ShotPresenter: ViewModifier {
    let column: TaskBoard.Column
    @Binding var opened: PreviewOpening?

    func body(content: Content) -> some View {
        if column == .done { content.previewPresenter($opened, reply: .cue) } else { content }
    }
}

private enum AdvancingSlot: Identifiable {
    case gap(pinned: Bool, BoardPulse.Tier)
    case work(TaskBoard.Work, moves: Bool)

    enum Key: Hashable {
        case gap(pinned: Bool, BoardPulse.Tier)
        case work(TaskBoard.Flight)
    }

    var id: Key {
        switch self {
        case .gap(let pinned, let tier): .gap(pinned: pinned, tier)
        case .work(let work, _): .work(work.id)
        }
    }

    static func slots(_ groups: [Workspace.Attention]) -> [AdvancingSlot] {
        groups.enumerated().flatMap { offset, group -> [AdvancingSlot] in
            let gap = offset > 0 && !(group.pinned && groups[offset - 1].pinned)
            let cards = group.work.enumerated().map { AdvancingSlot.work($1.work, moves: $1.running && $0 < BoardNow.maxMoving) }
            return (gap ? [.gap(pinned: group.pinned, group.tier)] : []) + cards
        }
    }
}

private struct BoardPile: View {
    let count: Int
    let action: () -> Void
    @Environment(\.palette) private var palette

    private static let step = Spacing.glyph
    private static let inset = Spacing.group

    var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.item) {
                Text("更早做完的 \(count)").lineLimit(1)
                Spacer(minLength: 0)
                Chevron(.forward)
            }
            .font(TaskMetrics.lineFont).emphasis(TaskBoard.Column.done.titleWeight).foregroundStyle(TaskBoard.Column.done.titleInk(palette))
            .padding(.vertical, BoardCardMetrics.compactPad)
            .boardCard()
            .background {
                ForEach([2, 1], id: \.self) { depth in
                    RoundedRectangle(cornerRadius: Radius.card).fill(palette.paperFill).opacity(depth == 1 ? 0.7 : 0.4)
                        .padding(.horizontal, CGFloat(depth) * Self.inset).offset(y: CGFloat(depth) * Self.step)
                }
            }
            .padding(.bottom, 2 * Self.step)
        }
        .buttonStyle(PressStyle(.card))
        .accessibilityValue("已折叠")
    }
}
