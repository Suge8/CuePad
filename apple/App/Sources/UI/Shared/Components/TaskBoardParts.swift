import CueStore
import SwiftUI

struct BoardColumn: View {
    let column: TaskBoard.Column
    let board: TaskBoard
    /// 单独开成一页时（`LanePage`）排在多大一块里：页头就是它的头，不画列头，天与浪铺到屏幕顶。四列并排时没有。
    var room: LaneRoom?
    /// 列头前面让出多少（`BoardColumns.scoped`）
    var headLead: CGFloat = 0
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.boardMoves) private var moves
    @Environment(\.boardBlank) private var blank
    @State private var opened: PreviewOpening?
    /// 今天以前做完的（`EarlierReading`），翻到哪读到哪；没读时看板只有每天几件
    @State private var earlier: [TaskBoard.Item]?
    @State private var reach = EarlierReading.Reach.none
    /// 在浪上点了哪一天：那天的读到了就翻过去
    @State private var sought: Date?
    @State private var atEnd = false

    var body: some View {
        lane
            .animation(Motion.nudge, value: column == .todo ? moves?.making : nil)
            #if os(macOS)
            .boardArea(column, on: board, face: face)
            #else
            .boardArea(column, on: board)
            #endif
            .modifier(ShotPresenter(column: column, opened: $opened))
            .background { if column == .done, reach != .none { EarlierReading(items: $earlier, reach: reach, fortnight: board.doneDays.past) } }
            .zIndex(moves?.lands(in: board.flights(column)) == true ? 1 : 0)
    }

    @ViewBuilder private var lane: some View {
        let scroll = ScrollViewReader { reader in
            ScrollView { cards.lineupStage(fades: column == .done) }
                .boardLane(column)
                .scrollBounceBehavior(.basedOnSize)
                .scrollClipDisabled()
                .modifier(LaneAnchor(column))
                .slidLane()
                .onChange(of: Sought(day: sought, read: earlier != nil)) { seek(in: reader) }
        }
        if room == nil {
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
        BoardColumnHeader(column: column, board: board)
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

        var project: UUID? {
            switch self {
            case .card(let item): item.task.projectID
            case .well: nil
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

    /// 滚动区里只有这一个懒加载栈，列顶那片也是它的一行。系统在开着读屏时按“这个栈比一屏高”决定要不要多摆一屏：
    /// 栈外面还有别的东西时，不到一屏高的栈也有几行在屏幕外，那几行摆与不摆算出的高度不同，两边来回推翻，iOS 26 上排版停不下来、卡死（26.5 实测）。
    private var cards: some View {
        let side = room == nil ? BoardCardMetrics.inset : Spacing.page
        return LazyVStack(spacing: column.light ? 0 : BoardCardMetrics.gap) {
            if !blank { crown.padding(.horizontal, room == nil ? side : 0).slid().id(Self.top) }
            content.frame(maxWidth: Spacing.reading, alignment: .leading).padding(.horizontal, side)
        }
        .scrollTargetLayout()
        .padding(.vertical, room == nil ? BoardCardMetrics.inset : 0).padding(.bottom, Spacing.section)
        .onChange(of: Reading(atEnd: atEnd, read: earlier?.count), initial: true) { if column == .done, atEnd { reach = earlier == nil ? .fortnight : .all } }
    }

    private var across: Int { room == nil ? 1 : 3 }

    private struct Sought: Equatable {
        let day: Date?
        let read: Bool
    }

    private struct Reading: Equatable {
        let atEnd: Bool
        let read: Int?
    }

    private static let top = "top"

    /// 列顶那一片：待办是天，做完的是浪
    @ViewBuilder private var crown: some View {
        switch column {
        case .todo: TodoSky(board: board, room: room).padding(.bottom, Spacing.item)
        case .done:
            if room != nil || !board.doneDays.isEmpty {
                DoneTide(days: board.doneDays, paged: room != nil) { day in
                    sought = day
                    if reach == .none { reach = .fortnight }
                }
                .padding(.bottom, Spacing.group)
            }
        case .advancing, .waiting: EmptyView()
        }
    }

    /// 那天没有的，翻到它前面最近有的一天
    private func seek(in reader: ScrollViewProxy) {
        guard let day = sought else { return }
        guard day < board.today else {
            sought = nil
            return withAnimation(Motion.glide) { reader.scrollTo(Self.top, anchor: .top) }
        }
        guard let earlier else { return }
        sought = nil
        let calendar = Calendar.current
        guard let near = earlier.lazy.compactMap(\.task.completedAt).map({ calendar.startOfDay(for: $0) }).first(where: { $0 <= day }) else { return }
        withAnimation(Motion.glide) { reader.scrollTo(DoneRow.ID.day(near), anchor: .top) }
    }

    @ViewBuilder private var content: some View {
        switch column {
        case .todo:
            let cells = todoCells
            ForEach(Array(cells.enumerated()), id: \.element.id) { index, cell in
                switch cell {
                case .card(let item):
                    let leads = index == 0 || cells[index - 1].project != item.task.projectID
                    card(item, look: .row(leads: leads, next: room != nil && index == 0))
                        .padding(.horizontal, Spacing.tight).padding(.top, leads && index > 0 ? Spacing.group : 0)
                        .boardDraggable(.task(item.id), flight: item.flight, session: item.agent?.state.sessionID, chip: { workspace.shownTitle(of: item.task) })
                case .well(let height): BoardWell().frame(height: height).boardFlight(.well)
                }
            }
            if board.todo.isEmpty, room == nil { empty("没有待办") }
        case .advancing:
            // 一个 ForEach 排完各档：卡换档是同一串里换位（让位），不是这一档删一张、那一档添一张（同一个飞行身份一删一添会从栈顶飞过来）
            ForEach(AdvancingSlot.slots(workspace.byAttention(board.advancing))) { slot in
                switch slot {
                case .gap:
                    Color.clear.frame(height: 0)
                case .work(let work):
                    card(work.item, look: .card, flight: work.id).boardDraggable(.task(work.item.id), flight: work.id, session: work.item.agent?.state.sessionID)
                        .zIndex(workspace.lineup.movers.contains(work.id) ? 1 : 0)
                }
            }
            if board.advancing.isEmpty { empty("拖一件待办到这里开始") }
        case .waiting:
            AwayMark(macs: board.away(at: workspace.services.speech)).font(Typography.meta).padding(.horizontal, Spacing.tight).slid()
            ForEach(board.outages) { OutageCard(outage: $0, look: .column).slid().transition(.opacity.unslid()) }
            ForEach(board.ready) { held in
                let session = held.session.sessionID
                waitFace(held).boardFlight(held.id).benchSpot(held.id)
                    .boardDraggable(.task(held.item.id), flight: held.id, session: session)
            }
            if board.held.isEmpty, board.outages.isEmpty { empty("没有等你的事") }
            if !board.later.isEmpty { LaterStack(held: board.later).padding(.horizontal, TaskMetrics.cardPadding).slid().transition(.opacity.unslid()) }
        case .done:
            DoneWall(rows: DoneRow.rows(today: board.done, earlier: earlier ?? [], days: board.doneDays, across: across), across: across) { card($0, look: $1) }
            Color.clear.frame(height: 1).onScrollVisibilityChange(threshold: 0.01) { atEnd = $0 }
        }
    }

    private func card(_ item: TaskBoard.Item, look: BoardTaskCard.Look, flight: TaskBoard.Flight? = nil) -> some View {
        taskFace(item, look: look).boardFlight(flight ?? item.flight).benchSpot(item.id)
    }

    private func taskFace(_ item: TaskBoard.Item, look: BoardTaskCard.Look) -> some View {
        BoardTaskCard(item: item, look: look, opened: $opened).boardDim(project: item.task.projectID)
    }

    private func waitFace(_ held: TaskBoard.Held) -> some View {
        BoardWaitCard(held: held, parking: workspace.parking)
    }

    #if os(macOS)
    private func face(_ flight: TaskBoard.Flight) -> AnyView? {
        if let item = board.todo.first(where: { $0.flight == flight }) { return AnyView(taskFace(item, look: .row(leads: true, next: false)).padding(.horizontal, Spacing.item).paper()) }
        if let work = board.advancing.first(where: { $0.id == flight }) {
            return AnyView(taskFace(work.item, look: .card))
        }
        return board.held.first { $0.id == flight }.map { AnyView(waitFace($0)) }
    }
    #endif

    /// 空列只写一句现状：加一件的入口是列头那颗加号（`LaneAct`），这里不再放第二个。
    @ViewBuilder private func empty(_ text: LocalizedStringResource) -> some View {
        if !blank {
            Text(verbatim: String(localized: text)).font(Typography.secondary).foregroundStyle(palette.ink3).multilineTextAlignment(.center)
                .padding(.horizontal, BoardCardMetrics.inset)
                .frame(maxWidth: .infinity, minHeight: 64)
                .background { BoardWell() }
                .slid().transition(.opacity.unslid())
        }
    }
}

/// 今天以前做完的，翻到才读，第一份在后台读、到了淡入：真实库里几百件要几十毫秒，不压在滚动的主线程上。
/// 先读浪上画着的那两周（点得到的每一天都在），翻到底再读全部。
private struct EarlierReading: View {
    enum Reach { case none, fortnight, all }

    @Binding var items: [TaskBoard.Item]?
    let reach: Reach
    /// 这两周里今天以前的一共几件
    let fortnight: Int
    @Environment(AppServices.self) private var services
    @Environment(Workspace.self) private var workspace

    private struct Range: Equatable {
        let project: UUID?
        let limit: Int
    }

    /// 两周里没几件时也读够一屏
    private static let least = 24

    var body: some View {
        let range = Range(project: workspace.scopedProject, limit: reach == .all ? -1 : max(Self.least, fortnight))
        Color.clear
            .observing(services.store, id: range, into: $items, animation: Motion.fade, waits: true, onError: workspace.fail) {
                try TaskBoard.earlierItems(from: $0, in: range.project, limit: range.limit)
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
    case work(TaskBoard.Work)

    enum Key: Hashable {
        case gap(pinned: Bool, BoardPulse.Tier)
        case work(TaskBoard.Flight)
    }

    var id: Key {
        switch self {
        case .gap(let pinned, let tier): .gap(pinned: pinned, tier)
        case .work(let work): .work(work.id)
        }
    }

    static func slots(_ groups: [BoardPulse.Attention]) -> [AdvancingSlot] {
        groups.enumerated().flatMap { offset, group -> [AdvancingSlot] in
            let gap = offset > 0 && !(group.pinned && groups[offset - 1].pinned)
            return (gap ? [.gap(pinned: group.pinned, group.tier)] : []) + group.work.map(AdvancingSlot.work)
        }
    }
}
