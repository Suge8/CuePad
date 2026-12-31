import CueStore
import Foundation

nonisolated struct CueNow: Codable, Hashable, Sendable {
    var name: String
    var cue: Brain
    var tally: Tally
    var advancing: Int
    /// 没有界面读它。可空：以后的 Mac 停发，装着这一版的手机照样解得出（行里、到点变化里的同）
    var subagents: Int?
    var items: [Item]
    var first: Wait?
    var at: Date
    var elsewhere: String? = nil
    var decay: [Decay] = []
    var unconfirmed = false
    var cueUntil: Date? = nil
    /// 在跑的 Agent 数（子代理也算）：只判活动还在不在（`hasConfirmedActivity`），不显示；岛与卡上报的是件数（`counts`）
    var agentCount: Int? = nil
    /// 刚完的（做完、新回复）让已有的实时活动再留到的时刻：两轮之间不收了又开，远程开一只要亮屏提醒、还占系统的额度。
    /// 从没截过的全量里取（`items` 只列得下几行，旧的未读回复会把刚到的挤出去）。
    var lingersUntil: Date? = nil
    /// 画的那一刻（`shown`）已没人担保的件数：最后确认时在等你或工作中，之后 Mac 的新内容没到、在线记录过了期。不进传输。
    var lapsed = 0

    enum CodingKeys: String, CodingKey {
        case name, cue, tally, advancing, subagents, items, first, at, elsewhere, agentCount
        case decay = "x", unconfirmed = "u", cueUntil = "v", lingersUntil = "l"
    }

    enum Brain: Codable, Hashable, Sendable {
        case away(String, failed: Bool)
        case idle
        case hearing
        case working(woke: String?, doing: String?, since: Date)
    }

    struct Tally: Codable, Hashable, Sendable {
        /// 等你的件数（`CueTally.waitingWorks`）：里面还有会话在问你的几件、只剩留给你的回复的几件
        var asks = 0
        var reply = 0
        var moving = 0
        var delegating = 0

        enum CodingKeys: String, CodingKey { case asks, reply, moving, delegating }

        var needsYou: Int { asks + reply }
        /// 等你的那件不再算工作中，两样相加不重
        var active: Int { needsYou + moving }
    }

    struct Item: Codable, Hashable, Sendable, Identifiable {
        enum Kind: String, Codable, Sendable, CaseIterable {
            case asks
            case reply
            case running
            case delegating
            case resting
            case unconfirmed
            case done

            /// 算在"几件等你"里（`Tally.needsYou`）
            var isWaiting: Bool { self == .asks || self == .reply }
            /// 算在"几件工作中"里（`Tally.moving`）
            var isMoving: Bool { self == .running || self == .delegating }
        }

        var id: String
        var kind: Kind
        var name: String
        var since: Date
        var subagents: Int?
        var slot = 0
        /// 留给你的不是答完、而是出错、被打断、一句没说就停下，或你的话没送到的：出错的种类（`Fault.Kind`）、`interrupted`、`silent` 或 `undelivered`。
        /// 不另加 `Kind`：手机上的旧版遇到不认得的 `Kind` 整份解不出，多一个字段它照旧略过。
        var stop: String?

        enum CodingKeys: String, CodingKey { case id, kind, name, since, subagents
            case slot = "p", stop = "e" }

        static let interrupted = WorkState.interrupted.rawValue
        /// 断了要他动手的一处：名字已经写着要做什么，不另写状态
        static let outage = "outage"
        static let silent = "silent"
        static let undelivered = "undelivered"

        var status: SessionShown.Status? {
            switch stop {
            case nil, Self.silent, Self.outage: kind.status
            // 停在断了的源头上，还算进行中
            case _ where kind.isMoving: .idle
            case Self.interrupted: .interrupted
            case Self.undelivered: .delivery(.failed(.reported("")))
            case let failure?: .failed(Fault.Kind(rawValue: failure) ?? .other)
            }
        }

        var label: String? {
            if stop == Self.outage { return nil }
            if kind.isMoving, let halt = stop.flatMap(Fault.Kind.init(rawValue:)) { return halt.waiting }
            return switch status {
            case .failed(let failure): failure.label
            case .interrupted: String(localized: "已中断")
            case .delivery: String(localized: "未送达")
            default: stop == Self.silent ? String(localized: "已停止") : kind == .unconfirmed ? nil : kind.label
            }
        }

        /// 进行中的一行说的是哪件任务；等你的、做完的另有自己的叫法，不是
        var task: UUID? { uuid(after: Self.working) }
        /// 等你的一行说的是哪件任务
        var waitingTask: UUID? { uuid(after: Self.waiting) }
        static func id(task: UUID) -> String { working + task.uuidString }
        static func id(waiting task: UUID) -> String { waiting + task.uuidString }
        private static let working = "task/", waiting = "wait/"
        private func uuid(after prefix: String) -> UUID? { id.hasPrefix(prefix) ? UUID(uuidString: String(id.dropFirst(prefix.count))) : nil }

        var expiry: Date? { kind == .done ? since.addingTimeInterval(CueNow.doneWindow) : nil }

        func isFresh(at date: Date) -> Bool { expiry.map { $0 > date } ?? true }
    }

    struct Wait: Codable, Hashable, Sendable {
        var title: String
        var detail: String?
        var open: URL
    }

    static let itemLimit = 8
    static let doneWindow: TimeInterval = 10 * 60
    static let slowStale: TimeInterval = 15 * 60
    static let thinking = String(localized: "思考中")

    var justDone: Item? { items.first { $0.kind == .done } }

    var beat: CueBeat {
        switch cue {
        case .away(_, let failed): failed ? .failed : .away
        case .working: .thinking
        case .hearing: .hearing
        case .idle: needsYou > 0 ? .waiting : justDone != nil ? .done : tally.delegating > 0 ? .delegating : .resting
        }
    }

    var isBusy: Bool {
        switch cue {
        case .hearing, .working: true
        case .away, .idle: false
        }
    }

    var needsYou: Int { tally.needsYou }

    var hasConfirmedActivity: Bool { isBusy || tally.asks > 0 || tally.moving > 0 || agentCount.map { $0 > 0 } == true }

    var isLive: Bool { hasConfirmedActivity || unconfirmed || lingersUntil.map { $0 > at } == true }

    var glance: Set<String> { Set(items.map { "\($0.id)/\($0.tone)" }) }

    /// 忙着的 Cue 只在托管它的 Mac 没了时才不可信：Cue 停了、歇了 Mac 会写状态，所以忙时只看 Mac 的在线租期 `cueUntil`。
    /// 没有租期却在忙，只有本机连不上同步、话还在路上那一种（`CuePresence.derive` 的 sending），App 里同样一直显示发送中，这里也不设期限。
    /// 不忙时内容来自读的那一刻 `at`，放久了不可信。不论哪种，`at` 都不进相等判断（`same(as:)`），只因重读不重推、不重载。
    var staleAt: Date { isBusy ? cueUntil ?? .distantFuture : min(at.addingTimeInterval(Self.slowStale), cueUntil ?? .distantFuture) }

    var settled: CueNow {
        guard isBusy else { return self }
        var now = self
        now.cue = .away(String(localized: "状态未确认"), failed: false)
        now.unconfirmed = true
        return now
    }

    func aged(to date: Date) -> CueNow {
        var now = self
        now.items.removeAll { !$0.isFresh(at: date) }
        return now
    }

    func nextChange(after date: Date) -> Date? {
        items.compactMap(\.expiry).filter { $0 > date }.min()
    }

    func shown(at date: Date) -> CueNow {
        var now = date >= staleAt ? settled : self
        for step in decay where step.at <= date { now.apply(step) }
        now.lapsed = tally.active - now.tally.active
        return now.aged(to: date)
    }

    func nextShownChange(after date: Date) -> Date? {
        [nextChange(after: date), staleAt > date && self != settled ? staleAt : nil, decay.first { $0.at > date }?.at].compactMap { $0 }.min()
    }

    func same(as other: CueNow) -> Bool {
        var other = other
        guard isLive == other.isLive else { return false }
        other.at = at
        return self == other
    }

    static let empty = CueNow(
        name: "Cue", cue: .idle, tally: Tally(), advancing: 0, subagents: 0, items: [], first: nil, at: .distantPast)
}

nonisolated extension CueNow: SnapshotFile {
    static let fileName = "cue-v2.json"
    static let widgetKind = "CuePadCue"
}

nonisolated extension CueNow {
    struct Entry: Hashable, Sendable, Identifiable {
        enum Kind: Hashable, Sendable { case waiting, working, unconfirmed }

        let kind: Kind
        let count: Int
        let tone: Tone
        var id: Kind { kind }
    }

    /// 名牌、会话条与小组件共用的那一句：等你的与工作中的各数几件，都没有就不写。
    var counts: [Entry] {
        [Entry(kind: .waiting, count: needsYou, tone: waitingTone), Entry(kind: .working, count: tally.moving, tone: .moving)]
            .filter { $0.count > 0 }
    }

    /// 只放得下一个读数的地方（灵动岛）：等你的，其次工作中的，再次状态未确认的；都没有才是 0 件工作中。
    var reading: Entry {
        if let first = counts.first { return first }
        let unconfirmed = lapsed > 0 ? lapsed : unconfirmedWorks
        return unconfirmed > 0 ? Entry(kind: .unconfirmed, count: unconfirmed, tone: .quiet) : Entry(kind: .working, count: 0, tone: .moving)
    }

    /// 读的那一刻就未确认的（另一台 Mac 不在线、转交没等到确认）。没有等你的与工作中的时，进行中的不是歇着就是未确认；
    /// 不数 `items` 里未确认的：它只列几行，推送放不下时先删的也是它们。
    private var unconfirmedWorks: Int {
        items.contains { $0.kind == .unconfirmed } ? advancing - items.count { $0.kind == .resting } : 0
    }

    var keyTone: Tone { needsYou > 0 ? waitingTone : isBusy || tally.moving > 0 ? .moving : .quiet }

    /// 没有在问你的，就照排在最前的那一件：锁屏卡写的、岛上计时的都是它。
    private var waitingTone: Tone { tally.asks > 0 ? .asks : items.first { $0.kind == .reply }?.tone ?? .reply }
}

nonisolated extension CueNow {
    enum Tone { case moving, asks, reply, failed, done, quiet }
}

nonisolated extension CueNow.Item {
    var tone: CueNow.Tone {
        switch status {
        case .failed, .delivery: .failed
        case .interrupted: .quiet
        default: kind.tone
        }
    }
}

nonisolated extension CueNow.Item.Kind {
    fileprivate var tone: CueNow.Tone {
        switch self {
        case .asks: .asks
        case .reply: .reply
        case .running, .delegating: .moving
        case .done: .done
        case .resting, .unconfirmed: .quiet
        }
    }

    var label: String {
        switch self {
        case .asks: String(localized: "等你回答")
        case .reply: String(localized: "新回复")
        case .running: String(localized: "工作中")
        case .delegating: String(localized: "等待子代理")
        case .resting: String(localized: "空闲")
        case .unconfirmed: String(localized: "状态未确认")
        case .done: String(localized: "已完成")
        }
    }

    /// 做完说的是任务，不是哪条会话的状态
    var status: SessionShown.Status? {
        switch self {
        case .asks: .asking
        case .reply: .awaitsReply
        case .running: .working(.thinking)
        case .delegating: .working(.delegating)
        case .resting: .idle
        case .unconfirmed: .unknown
        case .done: nil
        }
    }
}

nonisolated extension Fault.Kind {
    var label: String { words.text }
    /// 等得起、自己会接着做时
    var waiting: String { self == .offline ? String(localized: "等网络") : label }
}
