import CueStore
import Foundation
import Observation

/// 会话、会话条、看板与 Cue 此刻的样子是同一次读取（`Page`）：每次提交读一遍，个数出自同一份 `CueTally`，
/// 会话条的分组、看板的列头与 Cue 的页头在同一次换上（Cue 那份经 `cueFeed` 交给 `CueWatch` 与小组件）。看板不另读，不在眼前时也跟着换。
@Observable
final class SessionFeed {
    private(set) var items: [SessionListItem] = []
    private(set) var total = 0
    private(set) var live: [SessionListItem] = []
    private(set) var current: [SessionListItem] = []
    private(set) var recorded: [String: SessionState] = [:]
    private(set) var talks: [String: SessionTalk] = [:]
    private(set) var renames: [String: DeliveryRequest] = [:]
    private(set) var undelivered: [String: Int] = [:]
    private(set) var tasks: [String: SessionTask] = [:]
    private(set) var handoffs: [String: CueHandoff] = [:]
    private(set) var cue: CueDuty?
    private(set) var recentlyEnded: [SessionState] = []
    private(set) var flight: CueFlight?
    /// 带来 `flight` 的那份读出新反映的最早一次提交（`Observed.commit`）
    @ObservationIgnored private(set) var flightCommit = 0
    private(set) var rail = SessionRailData(waiting: [], advancing: [])
    private(set) var board = TaskBoard.empty
    let cueFeed: CueFeed
    private(set) var marks: [String: SessionMarks] = [:]
    /// 他来到这台的时刻（手机回到前台）：更早发生的不提示、不放动效，回来直接是最新的样子
    @ObservationIgnored var arrived = Date.distantPast
    @ObservationIgnored private var tracker = SessionAlertTracker()
    @ObservationIgnored private var watchers: [UUID: (Stops) -> Void] = [:]
    @ObservationIgnored fileprivate var following = false
    @ObservationIgnored private var seen: Date?
    private let launchedAt = Date()
    private let host: String?
    @ObservationIgnored private var start: Snapshot<Page>
    @ObservationIgnored private var page: Page
    private nonisolated static let endedWindow = 20

    private let widget: Bool

    init(store: CueStore, endedOn host: String?, widget: Bool, at moment: Speech.Moment) throws {
        self.host = host
        self.widget = widget
        start = try store.snapshot { [since = launchedAt] in try Page.read(from: $0, endedOn: host, since: since, widget: widget) }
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

    func relays(session: String) -> Bool { flight?.ends.contains { $0.session == session } == true }

    func relays(task: UUID) -> Bool { flight?.ends.contains { $0.task == task } == true }

    /// 这一次读取里停下来的会话。
    struct Stops {
        /// 该告诉他的
        var alerts: [SessionAlert]
        var failed: Set<UUID>
        /// 有会话转过来要他：问他、Cue 留给他。关着 App 时、不在眼前时转过来的不算
        var callsYou: Bool
    }

    func watchStops(_ body: @escaping (Stops) -> Void) -> UUID {
        let id = UUID()
        watchers[id] = body
        return id
    }

    func unwatchStops(_ id: UUID) { watchers[id] = nil }

    func stops() -> AsyncStream<Stops> {
        AsyncStream { continuation in
            let id = watchStops { continuation.yield($0) }
            continuation.onTermination = { [weak self] _ in Task { @MainActor in self?.unwatchStops(id) } }
        }
    }

    nonisolated struct Page: Sendable, Equatable {
        var items: [SessionListItem]
        var total: Int
        var ended: [SessionState] = []
        var cue: CueDuty?
        var handoffs: [String: CueHandoff]
        var relays: CueFlight.Facts
        var rail: SessionRailData
        var board: TaskBoard
        var cueRead: CueFeed.Read
        var marks: [String: SessionMarks]

        static func read(from store: isolated CueStore, endedOn host: String? = nil, since: Date = .now, widget: Bool = false) throws -> Page {
            let items = try store.sessionPage(.current).items
            let tally = try store.cueTally(), done = try store.tasksDoneByDay()
            return Page(
                items: items, total: try store.sessionCount(),
                ended: try host.map { try store.endedSessions(on: $0, since: since, limit: SessionFeed.endedWindow) } ?? [],
                cue: try store.cueDuty(), handoffs: try store.handoffs(items.map(\.state)), relays: try CueFlight.Facts.read(from: store),
                rail: try SessionRailData.read(from: store, tally: tally), board: try TaskBoard.read(from: store, tally: tally, done: done),
                cueRead: try CueFeed.Read.read(from: store, widget: widget, tally: tally, done: done), marks: try store.sessionMarks())
        }
    }

    func follow(_ services: AppServices) async throws {
        let since = launchedAt, host = host, widget = widget, clock = services.speechClock
        let ticking = Task { for await moment in Observations({ clock.moment }) { self.apply(self.page, at: moment) } }
        defer { ticking.cancel() }
        _ = tracker.alerts(for: live, cue: cue)
        // 重试再起时起点是启动（或开窗口）时那一份，画面可能已换过更新的：库比起点新就当场读一份，否则库回到起点那份的样子时跟随当没变、画面停在出错前
        if services.store.commits != start.version {
            start = try snapshot(services.store)
            take(start.value, commit: 0, version: start.version, for: services)
        }
        for try await page in services.store.observeCommits(from: start, { try Page.read(from: $0, endedOn: host, since: since, widget: widget) }) {
            take(page.value, commit: page.commit, version: page.version, for: services)
        }
    }

    private func take(_ page: Page, commit: Int, version: Int, for services: AppServices) {
        let before = self.page, since = max(launchedAt, arrived)
        let here = { (at: Date, host: String?) in at >= since && !services.syncing.fromCatchUp(commit, on: host) }
        if services.watched {
            services.stage.play(StateChange.between(before.board, page.board).filter { here($0.at, $0.host) })
        }
        apply(page, at: services.speechClock.moment)
        cueFeed.receive(page.cueRead, commit: commit, version: version)
        tell(from: before, to: page, here: here)
        if let next = page.relays.flight(after: seen) {
            seen = page.relays.latest
            flightCommit = commit
            flight = next
        }
    }

    private func tell(from before: Page, to page: Page, here: (Date, String?) -> Bool) {
        let alerts = tracker.alerts(for: live, cue: cue, since: arrived)
        let erred = { (items: [SessionListItem]) in Set(items.filter { $0.state.state == .known(.error) }.map(\.id)) }
        let failed = erred(page.items).subtracting(erred(before.items))
        guard !alerts.isEmpty || !failed.isEmpty else { return }
        let asking = Set(page.cueRead.digest.tally.waiting.map(\.session.id))
        let calls = alerts.contains {
            // Cue 现在交来的可能是早就停下的一条：交过来就是刚才，只看是不是追赶时从它那台带回来的
            $0.handed ? here(.now, page.cueRead.digest.hostID) : $0.kind == .waitingForUser && asking.contains($0.session) && here($0.since, $0.host)
        }
        for watcher in watchers.values { watcher(Stops(alerts: alerts, failed: failed, callsYou: calls)) }
    }

    private func snapshot(_ store: CueStore) throws -> Snapshot<Page> {
        try store.snapshot { [since = launchedAt, host, widget] in try Page.read(from: $0, endedOn: host, since: since, widget: widget) }
    }

    func apply(_ page: Page, at moment: Speech.Moment) {
        self.page = page
        if page.items != items { items = page.items }
        if page.total != total { total = page.total }
        set(\.recentlyEnded, page.ended)
        set(\.live, page.items.filter { $0.state.state != .known(.ended) })
        set(\.current, page.items.filter { $0.isCurrent(at: moment) })
        set(\.recorded, Dictionary(live.map { ($0.state.sessionID, $0.state) }) { first, _ in first })
        set(\.talks, Dictionary(current.map { ($0.state.sessionID, $0.talk) }) { first, _ in first })
        set(\.renames, Dictionary(current.compactMap { item in item.rename.map { (item.state.sessionID, $0) } }) { first, _ in first })
        set(\.undelivered, SessionListItem.undelivered(live, at: moment))
        set(\.tasks, Dictionary(live.compactMap { item in item.task.map { (item.state.sessionID, $0) } }) { first, _ in first })
        set(\.handoffs, page.handoffs)
        set(\.cue, page.cue)
        set(\.rail, page.rail)
        set(\.board, page.board)
        set(\.marks, page.marks)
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
        return String(localized: "会话、看板、\(cue)、小组件与灵动岛不再更新：看到的停在出错前")
        #else
        return String(localized: "会话、看板与 \(cue) 不再更新：看到的停在出错前")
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
        follow { for await _ in Observations({ (self.sessionFeed.marks, self.cueFeed.read.digest.unread) }) { await self.alerts?.dismissSeen() } }
    }
}
