import CueStore
import Foundation

nonisolated struct TaskBoard: Sendable, Equatable {
    enum Column: String, Codable, CaseIterable, Identifiable, Sendable {
        case todo, advancing, waiting, done

        var id: Self { self }

        static func of(_ task: Card, in tally: CueTally) -> Column {
            if tally.held.contains(task.id) { return .waiting }
            if tally.advancing.contains(where: { $0.id == task.id }) { return .advancing }
            switch task.status {
            case .done: return .done
            case .inProgress: return .advancing
            default: return .todo
            }
        }

        var title: String {
            switch self {
            case .todo: String(localized: "待办")
            case .advancing: String(localized: "进行中")
            case .waiting: String(localized: "等你")
            case .done: String(localized: "已完成")
            }
        }
    }

    enum Flight: Hashable, Sendable {
        case task(UUID), well
    }

    struct Item: Identifiable, Sendable, Equatable {
        var task: Card
        var project: Project?
        var steps: TaskProgress?
        var leaf: Card?
        var agent: SessionListItem?
        var reaching = false
        /// 这件事还没了结的开新会话请求（`pendingLaunches`），只给名字用（`TaskName`）。
        var launch: DeliveryRequest?
        var shot: CueShown?
        var id: UUID { task.id }
        var flight: Flight { .task(id) }
    }

    /// 进行中的一件：几步同时在做时几条会话（`agents`，照步骤的先后），各进各的；还没开会话的一条都没有。
    /// 它在等你时整件在等你那一段，别的还在跑的步骤跟着它（`Held.running`），不在这里另占一份。
    struct Work: Identifiable, Sendable, Equatable {
        var item: Item
        var agents: [SessionListItem]
        var id: Flight { item.flight }
        var agent: SessionListItem? { item.agent }
        var project: UUID { item.task.projectID }
    }

    /// 等你的一件：它在问你的每一步各一条（`asks`，先等的在前），别的还在跑的步骤跟在后面（`running`，照步骤的先后）。
    struct Held: Identifiable, Sendable, Equatable {
        struct Ask: Identifiable, Sendable, Equatable {
            var agent: SessionListItem
            var session: SessionState { agent.state }
            var id: String { session.sessionID }
        }

        var asks: [Ask]
        var item: Item
        var running: [SessionListItem] = []

        var id: Flight { item.flight }
        var agent: SessionListItem { asks[0].agent }
        var session: SessionState { agent.state }
        var project: UUID { item.task.projectID }
    }

    private(set) var todo: [Item]
    private(set) var advancing: [Work]
    private(set) var held: [Held]
    private(set) var done: [Item]
    /// 更早做完的，按项目数个数：收着时只写一个数，展开时列表另读（`earlierItems`）
    private(set) var earlier: [UUID: Int]

    var earlierCount: Int { earlier.values.reduce(0, +) }

    static let empty = TaskBoard(todo: [], advancing: [], held: [], done: [], earlier: [:])

    /// 一件一份（`CueTally.waitingWorks`）：在问你的那几步在前，停下来留给你的在后。
    private static func heldCards(
        _ tally: CueTally, from store: isolated CueStore, item: (Card) throws -> Item
    ) throws -> [Held] {
        let works = tally.waitingWorks
        let held = Set(works.flatMap(\.sessions).map(\.sessionID))
        let running = Dictionary(tally.works.map { ($0.id, $0.open.filter { $0.state.isWorking && !held.contains($0.sessionID) }) }) { first, _ in first }
        let agents = try store.sessionItems(sessionIDs: Array(held) + running.values.joined().map(\.sessionID))
        func agent(_ session: SessionState) -> SessionListItem { agents[session.sessionID] ?? SessionListItem(state: session) }
        return try works.compactMap { work in
            guard let card = try store.card(work.id) else { return nil }
            let asks = work.asking.map { Held.Ask(agent: agent($0)) } + work.replies.map { Held.Ask(agent: agent($0)) }
            return Held(asks: asks, item: try item(card), running: running[work.id].map { $0.map(agent) } ?? [])
        }
    }

    /// 谁换了段、原来在哪一段。看板上的状态变化只从这里出（`BoardMoves.read`）：要跟着状态变的动效接在它后面，不另记一份。
    func moved(from before: TaskBoard) -> [Flight: Column] {
        let was = before.columns
        return columns.reduce(into: [:]) { moved, card in
            if let old = was[card.key], old != card.value { moved[card.key] = old }
        }
    }

    func column(of flight: Flight) -> Column? { columns[flight] }

    func entered(from before: TaskBoard) -> Set<Flight> {
        Set(columns.keys).symmetricDifference(before.columns.keys)
    }

    private var columns: [Flight: Column] {
        Dictionary(Column.allCases.flatMap { column in flights(column).map { ($0, column) } }) { first, _ in first }
    }

    func flights(_ column: Column) -> [Flight] {
        switch column {
        case .todo: todo.map(\.flight)
        case .advancing: advancing.map(\.id)
        case .waiting: held.map(\.id)
        case .done: done.map(\.flight)
        }
    }

    /// 触屏上按住就拎起来的（`BoardLift`）。等你的不拎：上面是当场答的钮，按久了不该跟着手走；要挪它从长按的菜单里走，或等菜单出来再拖。
    var liftable: [(flight: Flight, card: DraggedCard)] { (advancing.map(\.item) + todo).map { ($0.flight, .task($0.id)) } }

    func count(_ column: Column) -> Int {
        switch column {
        case .todo: todo.count
        case .advancing: advancing.count
        case .waiting: held.count
        case .done: done.count
        }
    }

    /// 等你的那几件里有回答此刻发不出去的（它的 Mac 没开）：写在"几件等你"旁边，一处说清是哪台、什么时候能发，各张卡上只留一个记号（`MacOffMark`）。
    func unreachable(at moment: Speech.Moment) -> Dotted? {
        var macs: [MacUnreachable] = []
        for ask in held.flatMap(\.asks) {
            if let mac = MacUnreachable(ask.session, at: moment), !macs.contains(mac) { macs.append(mac) }
        }
        guard let first = macs.first else { return nil }
        return Dotted(macs.map(\.title).formatted(.list(type: .and)), first.next)
    }

    /// 顶上那个大数说哪一段（`BoardHeadline`）：最该看的在前，它空着才轮到下一个。
    var lead: Column? { [.waiting, .advancing, .todo, .done].first { count($0) > 0 } }

    func only(_ project: UUID?) -> TaskBoard {
        guard let project else { return self }
        let mine = { (item: Item) in item.task.projectID == project }
        var board = self
        board.todo = todo.filter(mine)
        board.advancing = advancing.filter { $0.project == project }
        board.held = held.filter { $0.project == project }
        board.done = done.filter(mine)
        board.earlier = earlier.filter { $0.key == project }
        return board
    }

    /// 进行中里任务自己的卡。
    private var started: [Item] { advancing.map(\.item) }

    private func placeable(_ id: UUID) -> Card? {
        let card = todo.first { $0.id == id }?.task ?? started.first { $0.id == id }?.task
        return card?.parentID == nil ? card : nil
    }

    func slots(for id: UUID) -> [Int] {
        guard let project = placeable(id)?.projectID else { return [] }
        func own(_ index: Int) -> Bool { todo.indices.contains(index) && todo[index].task.projectID == project }
        return (0...todo.count).filter { own($0 - 1) || own($0) }
    }

    func move(_ id: UUID, before target: UUID?) -> TaskMove? {
        let current = todo.firstIndex { $0.id == id }
        guard let dragged = placeable(id), id != target else { return nil }
        func previous(in list: ArraySlice<Item>) -> UUID? {
            list.last { $0.task.projectID == dragged.projectID && $0.task.parentID == nil && $0.id != id }?.id
        }
        let rest = todo.filter { $0.id != id }
        let index = target.flatMap { target in rest.firstIndex { $0.id == target } } ?? rest.count
        let after = previous(in: rest[..<index])
        if let current, after == previous(in: todo[..<current]) { return nil }
        return TaskMove(slot: .top(project: dragged.projectID), after: after)
    }

    enum Drop {
        case place(UUID, TaskMove?)
        case backToTodo(UUID, TaskMove?)
        case start(Card)
        case finish(Item)
    }

    func drop(_ card: DraggedCard, into column: Column, at slot: Int?) -> Drop? {
        switch (column, card) {
        case (.waiting, _), (_, .idea): return nil
        case (.todo, .task(let id)):
            let move = slot.flatMap { move(id, before: todo.indices.contains($0) ? todo[$0].id : nil) }
            if started.contains(where: { $0.id == id }) { return .backToTodo(id, move) }
            return slots(for: id).isEmpty ? nil : .place(id, move)
        case (.advancing, .task(let id)):
            return todo.first { $0.id == id }.map { .start($0.task) }
        case (.done, .task(let id)):
            return item(id).flatMap { $0.task.status == .done ? nil : .finish($0) }
        }
    }

    func item(_ id: UUID) -> Item? {
        todo.first { $0.id == id } ?? advancing.lazy.map(\.item).first { $0.id == id } ?? held.lazy.map(\.item).first { $0.id == id }
            ?? done.first { $0.id == id }
    }

    /// 共用的那次读取（`SessionFeed.Page`）里看板活着的部分：待办、进行中、等你、今天做完的与置顶的；更早做完的只数个数，展开时列表另读（`earlierItems`）。
    /// 列的归属与个数出自传进来的那份 `CueTally`，同会话条、Cue 的页头；日终把今天做完的挪进更早的由 `tasksDoneByDay` 在零点叫醒重读。
    static func read(from store: isolated CueStore, tally: CueTally, done: DoneByDay) throws -> TaskBoard {
        let open = TaskTree(try store.tasks(.inProgress, .todo).flatMap(\.tasks))
        let todo = open.roots.compactMap(open.task).filter { Column.of($0, in: tally) == .todo }
        let finished = done.recent.filter { Column.of($0, in: tally) == .done }
        let held = try tally.held.compactMap { try store.card($0) }
        let parts = try ItemParts(store, tally: tally, cards: todo + finished + held, finished: finished)
        let away = Self.away(tally)
        return TaskBoard(
            todo: todo.map(parts.item),
            advancing: tally.advancing.map { Work(item: parts.item($0.task), agents: parts.agents(of: $0)) },
            held: try heldCards(tally, from: store, item: parts.item),
            done: (finished.filter(\.isPinned) + finished.filter { !$0.isPinned }).map(parts.finished),
            earlier: Dictionary(grouping: done.earlier.filter { !away.contains($0.id) }, by: \.project).mapValues(\.count))
    }

    /// 单独读一份（测试、调试场景）。
    static func read(from store: isolated CueStore) throws -> TaskBoard {
        try read(from: store, tally: try store.cueTally(), done: try store.tasksDoneByDay())
    }

    /// "更早做完的"展开着时的列表，`project` 为 nil 是全部项目。
    static func earlierItems(from store: isolated CueStore, in project: UUID?) throws -> [Item] {
        let tally = try store.cueTally(), away = Self.away(tally)
        let cards = try store.tasksDoneEarlier(in: project).filter { !away.contains($0.id) }
        let parts = try ItemParts(store, tally: tally, cards: cards, finished: cards)
        return cards.map(parts.finished)
    }

    /// 做完了、却还在等你或在进行中的（`Column.of`）：不算进做完那一列。
    private static func away(_ tally: CueTally) -> Set<UUID> { tally.held.union(tally.advancing.map(\.id)) }
}

nonisolated extension CueBoardItem {
    /// 开着的会话，照步骤的先后；一条会话管着几步的只算一次。
    var open: [SessionState] {
        var seen = Set<String>()
        return leaves.compactMap(\.session).filter { $0.state != .known(.ended) && seen.insert($0.sessionID).inserted }
    }
}
