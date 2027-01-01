import CueStore
import Foundation
import Observation
import Synchronization

/// 会话、会话条、看板与 Cue 此刻的样子是同一次读取（`Page`）：每次提交读一遍，个数出自同一份 `CueTally`，
/// 会话条的分组、看板的列头与 Cue 的页头在同一次换上（Cue 那份经 `cueFeed` 交给 `CueWatch` 与小组件）。看板不另读，不在眼前时也跟着换。
@Observable
final class SessionFeed {
    private(set) var items: [SessionListItem] = []
    /// 同 `items`，按会话名记：只看其中一条的读这里
    let sessions = Cells<String, SessionListItem>()
    private(set) var total = 0
    private(set) var live: [SessionListItem] = []
    private(set) var current: [SessionListItem] = []
    private(set) var recorded: [String: SessionState] = [:]
    private(set) var talks: [String: SessionTalk] = [:]
    private(set) var renames: [String: DeliveryRequest] = [:]
    private(set) var undelivered: [String: Int] = [:]
    private(set) var tasks: [String: SessionTask] = [:]
    /// 没结束的各用着哪个模型
    private(set) var models: [String: ModelOption] = [:]
    private(set) var handoffs: [String: CueHandoff] = [:]
    private(set) var cue = CueDuty.off
    private(set) var recentlyEnded: [SessionState] = []
    /// Cue 刚派出去的；追赶同步带回来的不算：那是不在眼前时发生过的事
    private(set) var flight: CueFlight?
    private(set) var rail = SessionRailData(waiting: [], advancing: [])
    private(set) var board = TaskBoard.empty
    private(set) var links = AgentLinks()
    /// 会话条里展开着的项目各自底下的行（`list`）
    private(set) var children: [UUID: RailProjectData] = [:]
    let cueFeed: CueFeed
    private(set) var marks: [String: SessionMarks] = [:]
    /// 他来到这台的时刻（手机回到前台）：更早发生的不提示、不放动效，回来直接是最新的样子
    @ObservationIgnored var arrived = Date.distantPast
    @ObservationIgnored private var tracker = SessionAlertTracker()
    @ObservationIgnored private var watchers: [UUID: AsyncStream<Stops>.Continuation] = [:]
    @ObservationIgnored fileprivate var following = false
    @ObservationIgnored private var seen: Date?
    private let launchedAt = Date()
    private let store: CueStore
    private let host: String?
    /// 展开着哪几个项目：主线程上改，每次读取时取
    private let listing: Listing
    @ObservationIgnored private var listers: [UUID: UUID] = [:]
    @ObservationIgnored private var start: Snapshot<Page>
    @ObservationIgnored private var page: Page
    private nonisolated static let endedWindow = 20

    private let widget: Bool

    init(store: CueStore, endedOn host: String?, widget: Bool, at moment: Speech.Moment) throws {
        self.store = store
        self.host = host
        self.widget = widget
        listing = Listing(ChildrenAsk(at: moment))
        start = try store.snapshot { [since = launchedAt, listing] in try Page.read(from: $0, endedOn: host, since: since, widget: widget, children: listing.ask) }
        page = start.value
        cueFeed = CueFeed(start.value.cueRead, version: start.version)
        seen = start.value.relays.latest
        apply(start.value, at: moment)
    }

    /// 还没跟上库（`follow` 没起）而库又提交过：当场重读一份当起点。界面建起时要的是库此刻的样子，不是建服务时那一份
    /// （Mac 启动时先建界面、后起跟随；测试里先写库、再建界面）。读不出就留着原来的起点：同一份读取跟随起来时照样报出来。
    fileprivate func catchUp(_ store: CueStore, at moment: Speech.Moment) {
        guard !following, store.commits != start.version, let next = try? snapshot(store) else { return }
        start = next
        seen = start.value.relays.latest
        cueFeed.restart(start.value.cueRead, version: start.version)
        apply(start.value, at: moment)
    }

    /// 不等观察，当场换成库此刻的样子；读不出就留给观察。
    func reread() {
        guard let next = try? snapshot(store) else { return }
        apply(next.value, at: listing.ask.at)
        cueFeed.receive(next.value.cueRead, commit: next.version, version: next.version)
    }

    /// 这一次读取里停下来的会话。
    struct Stops {
        /// 该告诉他的
        var alerts: [SessionAlert]
        /// 刚出错的
        var failed: Set<UUID>
        /// 有会话转过来要他：问他、Cue 留给他。关着 App 时、不在眼前时转过来的不算
        var callsYou: Bool
    }

    func stops() -> AsyncStream<Stops> {
        let id = UUID(), (stops, sink) = AsyncStream<Stops>.makeStream()
        watchers[id] = sink
        sink.onTermination = { [weak self] _ in Task { @MainActor in self?.watchers[id] = nil } }
        return stops
    }

    nonisolated struct Page: Sendable, Equatable {
        var items: [SessionListItem]
        var total: Int
        var ended: [SessionState] = []
        var cue = CueDuty.off
        var handoffs: [String: CueHandoff]
        var relays: CueFlight.Facts
        var rail: SessionRailData
        var board: TaskBoard
        var cueRead: CueFeed.Read
        var marks: [String: SessionMarks]
        var links: AgentLinks
        var children: Children

        static func read(
            from store: isolated CueStore, endedOn host: String? = nil, since: Date = .now, widget: Bool = false, children: ChildrenAsk = ChildrenAsk(at: .always())
        ) throws -> Page {
            let items = try store.sessionPage(.current).items
            let tally = try store.cueTally(), done = try store.tasksDoneByDay(), cue = try store.cueDuty()
            return Page(
                items: items, total: try store.sessionCount(),
                ended: try host.map { try store.endedSessions(on: $0, since: since, limit: SessionFeed.endedWindow) } ?? [],
                cue: cue, handoffs: try store.handoffs(items.map(\.state), cue), relays: try CueFlight.Facts.read(from: store),
                rail: try SessionRailData.read(from: store, tally: tally), board: try TaskBoard.read(from: store, tally: tally, done: done),
                cueRead: try CueFeed.Read.read(from: store, widget: widget, tally: tally, done: done), marks: try store.sessionMarks(),
                links: try store.part(AgentLinks.self), children: try Children.read(children, from: store))
        }
    }

    /// 展开着的项目各列几条、按哪一刻读。读出来的那份带着当时问的是什么（`Children.ask`）：问的变了（又展开一个、多看几条、钟面走了）就当场重读。
    nonisolated struct ChildrenAsk: Sendable, Equatable {
        var limits: [UUID: Int] = [:]
        var at: Speech.Moment
    }

    nonisolated struct Children: Sendable, Equatable {
        var ask: ChildrenAsk
        var lists: [UUID: RailProjectData]

        static func read(_ ask: ChildrenAsk, from store: isolated CueStore) throws -> Children {
            Children(ask: ask, lists: try ask.limits.reduce(into: [:]) { $0[$1.key] = try RailProjectData.read(project: $1.key, limit: $1.value, at: ask.at, from: store) })
        }
    }

    private nonisolated final class Listing: Sendable {
        private let state: Mutex<ChildrenAsk>
        init(_ ask: ChildrenAsk) { state = Mutex(ask) }
        var ask: ChildrenAsk {
            get { state.withLock { $0 } }
            set { state.withLock { $0 = newValue } }
        }
    }

    /// 这张卡交给的那条会话
    func session(on card: UUID) -> SessionListItem? {
        links.sessions[card].flatMap { sessions[$0] ?? links.ended[$0] }
    }

    /// 展开一个项目，或换它列几条。`lister` 是要它的那一处：收起又马上展开时，旧的那处后走，不把新的也收了。
    func list(_ project: UUID, limit: Int, for lister: UUID) {
        listers[project] = lister
        listing.ask.limits[project] = limit
        settleChildren()
    }

    func unlist(_ project: UUID, for lister: UUID) {
        guard listers[project] == lister else { return }
        listers[project] = nil
        listing.ask.limits[project] = nil
        settleChildren()
    }

    /// 手上这份问的不是此刻要的就当场重读；读不出就留着原来的，跟随照样报出来。
    private func settleChildren() {
        let ask = listing.ask
        if page.children.ask != ask, let next = try? store.snapshot({ try Children.read(ask, from: $0) }) { page.children = next.value }
        set(\.children, page.children.lists)
    }

    func follow(_ services: AppServices) async throws {
        let since = launchedAt, host = host, widget = widget, listing = listing, clock = services.speechClock
        let ticking = Task { for await moment in Observations({ clock.moment }) { self.apply(self.page, at: moment) } }
        defer { ticking.cancel() }
        _ = tracker.alerts(for: live, cue: cue)
        // 重试再起时起点是启动（或开窗口）时那一份，画面可能已换过更新的：库比起点新就当场读一份，否则库回到起点那份的样子时跟随当没变、画面停在出错前
        if services.store.commits != start.version {
            start = try snapshot(services.store)
            take(start.value, commit: 0, version: start.version, for: services)
        }
        for try await page in services.store.observeCommits(from: start, { try Page.read(from: $0, endedOn: host, since: since, widget: widget, children: listing.ask) }) {
            take(page.value, commit: page.commit, version: page.version, for: services)
        }
    }

    private func take(_ page: Page, commit: Int, version: Int, for services: AppServices) {
        let before = self.page, since = max(launchedAt, arrived)
        let here = { (at: Date, host: String?) in at >= since && !services.syncing.fromCatchUp(commit, on: host) }
        if services.watched {
            services.stage.play(StateChange.between(before, page).filter { here($0.at, $0.host) })
        }
        apply(page, at: services.speechClock.moment)
        cueFeed.receive(page.cueRead, commit: commit, version: version)
        tell(from: before, to: page, here: here)
        if let next = page.relays.flight(after: seen) {
            seen = page.relays.latest
            if !services.syncing.fromCatchUp(commit, on: page.cueRead.digest.hostID) { flight = next }
        }
    }

    private func tell(from before: Page, to page: Page, here: (Date, String?) -> Bool) {
        let alerts = tracker.alerts(for: live, cue: cue, since: arrived) { state, handed in
            // Cue 现在交来的可能是早就停下的一条：交过来就是刚才，只看是不是追赶时从它那台带回来的
            handed ? here(.now, page.cueRead.digest.hostID) : here(state.stateSince, state.hostID)
        } + broken(from: before.board.outages, to: page.board.outages) { here(.now, $0) }
        let erred = { (items: [SessionListItem]) in items.map(\.state).filter { $0.state == .known(.error) && $0.halt == nil } }
        let failed = Set(erred(page.items).filter { here($0.stateSince, $0.hostID) }.map(\.id)).subtracting(erred(before.items).map(\.id))
        guard !alerts.isEmpty || !failed.isEmpty else { return }
        let asking = Set(page.cueRead.digest.tally.waiting.map(\.session.id))
        let calls = alerts.contains { $0.fresh && ($0.handed || $0.kind == .waitingForUser && asking.contains($0.session)) }
        for watcher in watchers.values { watcher.yield(Stops(alerts: alerts, failed: failed, callsYou: calls)) }
    }

    /// 一处断了要他动手，只由停在这里的头一条说一次；几条一起停、后面又停下的都不再说。只断了 Cue 的，它自己那句就是。
    private func broken(from before: [Outage], to now: [Outage], fresh: (String) -> Bool) -> [SessionAlert] {
        now.compactMap { outage in
            guard !before.contains(where: { $0.id == outage.id }), let session = outage.asker,
                  let item = live.first(where: { $0.id == session.id }) else { return nil }
            return SessionAlert(item, .waitingForUser, left: CueLeft(stopOf: session), fresh: fresh(session.hostID))
        }
    }

    private func snapshot(_ store: CueStore) throws -> Snapshot<Page> {
        try store.snapshot(after: start) { [since = launchedAt, host, widget, listing] in try Page.read(from: $0, endedOn: host, since: since, widget: widget, children: listing.ask) }
    }

    func apply(_ page: Page, at moment: Speech.Moment) {
        self.page = page
        listing.ask.at = moment
        settleChildren()
        if page.items != items {
            items = page.items
            sessions.show(Dictionary(items.map { ($0.state.sessionID, $0) }) { first, _ in first })
        }
        if page.total != total { total = page.total }
        set(\.recentlyEnded, page.ended)
        set(\.live, page.items.filter { $0.state.state != .known(.ended) })
        set(\.current, page.items.filter { $0.isCurrent(at: moment) })
        set(\.recorded, Dictionary(live.map { ($0.state.sessionID, $0.state) }) { first, _ in first })
        set(\.talks, Dictionary(current.map { ($0.state.sessionID, $0.talk) }) { first, _ in first })
        set(\.renames, Dictionary(current.compactMap { item in item.rename.map { (item.state.sessionID, $0) } }) { first, _ in first })
        set(\.undelivered, SessionListItem.undelivered(live, at: moment))
        set(\.tasks, Dictionary(live.compactMap { item in item.task.map { (item.state.sessionID, $0) } }) { first, _ in first })
        set(\.models, Dictionary(live.compactMap { item in item.state.model.map { (item.state.sessionID, $0) } }) { first, _ in first })
        set(\.handoffs, page.handoffs)
        set(\.cue, page.cue)
        set(\.rail, page.rail)
        set(\.board, page.board)
        set(\.marks, page.marks)
        set(\.links, page.links)
    }

    private func set<Value: Equatable>(_ path: ReferenceWritableKeyPath<SessionFeed, Value>, _ value: Value) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }
}

extension AppServices {
    /// 建界面时调（`Workspace`）：会话、看板、Cue 的起点是库此刻的样子。
    func catchUpSessionFeed() { sessionFeed.catchUp(store, at: speechClock.moment) }

    private var sessionFeedStopped: String {
        let cue = cueFeed.read.digest.name
        #if os(iOS)
        return String(localized: "会话、看板、\(cue)、小组件与灵动岛已停止更新，内容可能过时")
        #else
        return String(localized: "会话、看板与 \(cue) 已停止更新，内容可能过时")
        #endif
    }

    /// 只起一份：启动时起，`cueUpdates` 与 `CueWatch.follow` 也要它（没走启动、只跟着 Cue 的那几处，如测试）。
    /// 出错停下时只报这一条（跟着 Cue 的各处、小组件、实时活动不另报，等它再起来接着收），由它的"重试"再起。
    func startSessionFeed() {
        guard !sessionFeed.following else { return }
        sessionFeed.following = true
        follow(stopping: { self.sessionFeedStopped }, stopsWork: true, restartable: true) {
            try await self.sessionFeed.follow(self)
        }
        follow { for await _ in Observations({ (self.sessionFeed.marks, self.cueFeed.read.digest.unread, self.cueFeed.read.digest.duty.laters) }) { await self.alerts?.dismissSeen() } }
    }
}
