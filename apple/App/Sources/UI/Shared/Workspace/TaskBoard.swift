import CueStore
import Foundation

nonisolated struct TaskBoard: Sendable, Equatable {
    enum Column: String, Codable, CaseIterable, Identifiable, Sendable {
        case todo, advancing, waiting, done

        var id: Self { self }

        static func of(_ task: Card, in tally: CueTally) -> Column {
            if tally.held.contains(task.id) { return .waiting }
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
        /// 这件事还没了结的开新会话请求（`CueBoardItem.launch`）
        var launch: DeliveryRequest?
        /// 做完时 Cue 交的结论与第一张图
        var evidence: [String] = []
        var shot: CueShown?
        var id: UUID { task.id }
        var flight: Flight { .task(id) }
    }

    /// 进行中的一张卡：一件任务一张；它在等你时整件在等你列，别的还在跑的步骤写在那张卡里（`Held.running`），不在这里另占一张。
    struct Work: Identifiable, Sendable, Equatable {
        var item: Item
        var id: Flight { item.flight }
        var agent: SessionListItem? { item.agent }
        var project: UUID { item.task.projectID }
    }

    /// 等你的一张卡：一件任务一张，它在问你的每一步各一块（`asks`，先等的在前），别的还在跑的步骤（`running`）在卡里写一行。
    struct Held: Identifiable, Sendable, Equatable {
        struct Ask: Identifiable, Sendable, Equatable {
            var agent: SessionListItem
            var session: SessionState { agent.state }
            var id: String { session.sessionID }
        }

        var asks: [Ask]
        var item: Item
        var running: [SessionListItem] = []
        /// 他先放着
        var later = false

        var id: Flight { item.flight }
        var agent: SessionListItem { asks[0].agent }
        var session: SessionState { agent.state }
        var project: UUID { item.task.projectID }
    }

    private(set) var todo: [Item]
    private(set) var advancing: [Work]
    private(set) var held: [Held]
    /// 断了、要他动手的几处（`CueTally.outages`），排在等你的最前面
    private(set) var outages: [Outage] = []
    private(set) var done: [Item]
    /// 做完的每一件，按项目、按做完那天（零点）数个数，置顶的、收进归档的都算；`DoneDays.span` 天以前的都算在 `.distantPast` 上。今天以前的列表另读（`earlierItems`）
    private(set) var finished: [UUID: [Date: Int]]
    /// 最近两周每天用掉多少 token（`CueStore.tokens`）；只看一个项目时没有：它不按项目分
    private(set) var tokens: [TokenDay: Int] = [:]
    /// 读这一份时的今天零点
    private(set) var today: Date

    static let empty = TaskBoard(todo: [], advancing: [], held: [], done: [], finished: [:], today: .distantPast)

    /// 一件一张卡（`CueTally.waitingWorks`）：在问你的那几步在前，停下来留给你的在后；这件任务别的步骤还在跑的会话在卡里写一行。
    private static func heldCards(
        _ tally: CueTally, from store: isolated CueStore, item: (Card) throws -> Item
    ) throws -> [Held] {
        let works = tally.waitingWorks
        let held = Set(works.flatMap(\.sessions).map(\.sessionID))
        let running = Dictionary(tally.works.map { ($0.id, $0.sessions.filter { $0.state.isWorking && !held.contains($0.sessionID) }) }) { first, _ in first }
        let agents = try store.sessionItems(sessionIDs: Array(held) + running.values.joined().map(\.sessionID))
        func agent(_ session: SessionState) -> SessionListItem { agents[session.sessionID] ?? SessionListItem(state: session) }
        return try works.compactMap { work in
            guard let card = try store.card(work.id) else { return nil }
            let asks = work.asking.map { Held.Ask(agent: agent($0)) } + work.replies.map { Held.Ask(agent: agent($0)) }
            return Held(asks: asks, item: try item(card), running: running[work.id].map { $0.map(agent) } ?? [], later: work.later)
        }
    }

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

    /// 做完那一列数的是今天做完几件，与浪上今天那一格同一个数：早做完、置顶留在列里的（`done`）算在它做完的那天，今天做完又归档了的也还算。
    func count(_ column: Column) -> Int {
        switch column {
        case .todo: todo.count
        case .advancing: advancing.count
        case .waiting: held.count { !$0.later } + outages.count
        case .done: doneDays.today
        }
    }

    /// 今天做完的那几件：置顶留在列里的更早的不算
    var fresh: [Item] { done.filter { ($0.task.completedAt ?? .distantPast) >= today } }

    /// 此刻要他回的，与他先放着的
    var ready: [Held] { held.filter { !$0.later } }
    var later: [Held] { held.filter(\.later) }

    /// 等你的与进行中的里，话此刻送不到的那几台 Mac：页上只写一处（`AwayMark`）。
    func away(at moment: Speech.Moment) -> [MacAway] {
        let sessions = held.flatMap(\.asks).map(\.session) + advancing.compactMap { $0.item.agent?.state }.filter { $0.state != .known(.ended) }
        return sessions.reduce(into: []) { macs, session in
            if let mac = session.away(at: moment), !macs.contains(mac) { macs.append(mac) }
        }
    }

    func only(_ project: UUID?) -> TaskBoard {
        guard let project else { return self }
        let mine = { (item: Item) in item.task.projectID == project }
        var board = self
        board.todo = todo.filter(mine)
        board.advancing = advancing.filter { $0.project == project }
        board.held = held.filter { $0.project == project }
        board.outages = outages.filter { $0.sessions.contains { $0.projectID == project } }
        board.done = done.filter(mine)
        board.finished = finished.filter { $0.key == project }
        board.tokens = [:]
        return board
    }

    /// 交给了 Agent、还没做完的：进行中的与等你的，拖回待办就是收回。
    private var started: [Item] { advancing.map(\.item) + held.map(\.item).filter { $0.task.completedAt == nil } }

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

    /// 共用的那次读取（`SessionFeed.Page`）里看板活着的部分：待办、进行中、等你、今天做完的与置顶的；更早做完的只数每天几件，列表翻到时另读（`earlierItems`）。
    /// 列的归属与个数出自传进来的那份 `CueTally`，同会话条、Cue 的页头；日终把今天做完的挪进更早的由 `tasksDoneByDay` 在零点叫醒重读。
    static func read(from store: isolated CueStore, tally: CueTally, done: DoneByDay) throws -> TaskBoard {
        let open = TaskTree(try store.tasks(.inProgress, .todo).flatMap(\.tasks))
        let todo = open.roots.compactMap(open.task).filter { Column.of($0, in: tally) == .todo }
        let finished = done.recent.filter { Column.of($0, in: tally) == .done }
        let held = try tally.held.compactMap { try store.card($0) }
        let parts = try ItemParts(store, tally: tally, cards: todo + finished + held, finished: finished)
        let away = tally.held, first = DoneDays.first(before: done.today), calendar = Calendar.current
        return TaskBoard(
            todo: todo.map(parts.item),
            advancing: tally.advancing.map { Work(item: parts.item($0.task)) },
            held: try heldCards(tally, from: store, item: parts.item), outages: tally.outages,
            done: (finished.filter(\.isPinned) + finished.filter { !$0.isPinned }).map(parts.finished),
            finished: done.all.reduce(into: [:]) { days, one in
                guard !away.contains(one.id) else { return }  // 做完了、却还在等你（`Column.of`）
                days[one.project, default: [:]][one.at < first ? .distantPast : calendar.startOfDay(for: one.at), default: 0] += 1
            },
            tokens: try store.tokens(since: first), today: done.today)
    }

    /// 单独读一份（测试、调试场景）。
    static func read(from store: isolated CueStore) throws -> TaskBoard {
        try read(from: store, tally: try store.cueTally(), done: try store.tasksDoneByDay())
    }

    /// 今天以前做完的，最近的 `limit` 件，`project` 为 nil 是全部项目。
    static func earlierItems(from store: isolated CueStore, in project: UUID?, limit: Int = -1) throws -> [Item] {
        let tally = try store.cueTally(), away = tally.held
        let cards = try store.tasksDoneEarlier(in: project, limit: limit < 0 ? limit : limit + away.count).filter { !away.contains($0.id) }
        let parts = try ItemParts(store, tally: tally, cards: cards, finished: cards)
        return cards.map(parts.finished)
    }
}
