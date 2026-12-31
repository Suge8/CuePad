import CueStore
import Foundation

nonisolated extension CueNow {
    struct Local: Equatable, Sendable {
        var waiting: String?
        var here: String?
    }

    /// rows：最多列几行。出这台机器的（岛、小组件）照 `itemLimit`
    init(_ digest: CueDigest, at moment: Speech.Moment, local: Local, rows: Int = itemLimit) {
        let presence = CuePresence.derive(digest, at: moment)
        // 他对 Cue 说的还没交到、那台又睡着或连不上：活动留着，等它回来
        let held = digest.lastYou.map { $0.delivered == nil } == true && !presence.isSending
        var runtime = RuntimeTimeline(digest, at: moment)
        let items = Self.limited(Self.items(digest, outages: runtime.outages, waiting: runtime.waiting, works: runtime.items, at: moment.now), to: rows).enumerated().map { index, item in
            var item = item
            item.slot = index
            return item
        }
        let host = digest.hostName ?? MacAgents.unnamed
        let agentCount = runtime.agentCount
        let finished = runtime.waiting.flatMap(\.replies).map(\.stateSince) + digest.done.compactMap(\.task.completedAt)
        self.init(
            name: digest.name, cue: Self.brain(presence, digest: digest, local: local, at: moment.now),
            tally: runtime.tally, advancing: runtime.advancing, subagents: runtime.subagents, items: items,
            first: runtime.first, at: moment.now,
            elsewhere: digest.enabled && local.here != nil && digest.hostID != local.here ? String(localized: "在「\(host)」上运行") : nil,
            decay: runtime.decay(visible: items), unconfirmed: runtime.unconfirmed || presence.isUnconfirmed || held || (!digest.hostOnline && digest.state?.state.isWorking == true), cueUntil: digest.hostUntil, agentCount: agentCount,
            lingersUntil: finished.max().map { $0.addingTimeInterval(Self.doneWindow) })
    }

    /// 按会话认，不按件：一件里第二步后来才问的，行上不多一行，也是刚开始等你的事。
    static func newest(_ digest: CueDigest, at moment: Speech.Moment) -> Item? {
        let runtime = RuntimeTimeline(digest, at: moment)
        let started = runtime.works.filter { !$0.held && $0.kind == .running }.map { work in
            var item = work.item
            item.since = work.began ?? item.since
            return item
        }
        let asked = runtime.waiting.flatMap { work in
            work.asking.map { Item(id: "session/\($0.sessionID)", kind: .asks, name: title(work.name), since: $0.stateSince, subagents: 0) }
        }
        return (asked + started).max { $0.since < $1.since }
    }

    private static func brain(_ presence: CuePresence, digest: CueDigest, local: Local, at now: Date) -> Brain {
        if presence == .disabled, let waiting = local.waiting { return .away(waiting, failed: false) }
        return switch presence {
        case .disabled, .asleep, .unconfirmed, .unreachable:
            .away(presence.line(host: digest.hostName ?? MacAgents.unnamed, ranBefore: digest.hostID != nil) ?? digest.name, failed: presence.isUnreachable)
        case .idle: .idle
        case .sending: .hearing
        case .working:
            .working(
                woke: digest.woke?.text, doing: presence.isUsingTool ? presence.progress : nil,
                since: digest.woke?.at ?? digest.lastYou?.delivered ?? digest.state?.modifiedAt ?? now)
        }
    }

    private static func items(_ digest: CueDigest, outages: [Outage], waiting: [CueTally.WaitingWork], works: [Item], at now: Date) -> [Item] {
        let done = digest.done.compactMap { item in
            item.task.completedAt.map { Item(id: "done/\(item.id.uuidString)", kind: .done, name: title(item.name), since: $0, subagents: 0) }
        }.filter { $0.isFresh(at: now) }
        return Item.Kind.allCases.flatMap { kind in (outages.map(row) + waiting.map(row) + works + done).filter { $0.kind == kind } }
    }

    /// 等你的一件一行，同会话条的一张卡：写最先等你的那一步（在问你的在前，其后是停下来留给你的）的状态与它等了多久。
    static func row(_ work: CueTally.WaitingWork) -> Item {
        let session = work.sessions[0]
        return Item(
            id: Item.id(waiting: work.id), kind: work.asking.isEmpty ? .reply : .asks, name: title(work.name), since: session.waitsSince, subagents: 0,
            stop: stop(of: session))
    }

    /// 断了要他动手的一处一行，写要他做的那件事。
    static func row(_ outage: Outage) -> Item {
        Item(id: "outage/\(outage.id.host)/\(outage.id.kind.rawValue)/\(outage.fault.source.provider)", kind: .asks, name: outage.fault.request, since: outage.since, subagents: 0, stop: Item.outage)
    }

    /// 等你的那一停不是答完的：你的话没送到、出错、被打断，或一句没说。照它停下时的样子认，它的 Mac 睡着也一样。
    private static func stop(of session: SessionState) -> String? {
        if session.stranded != nil { return Item.undelivered }
        return switch session.state.known {
        case .error: (session.fault?.kind ?? .other).rawValue
        case .interrupted: Item.interrupted
        default: session.saidNothing ? Item.silent : nil
        }
    }

    private static func limited(_ items: [Item], to rows: Int) -> [Item] {
        guard items.count > rows, let done = items.first(where: { $0.kind == .done }) else { return Array(items.prefix(rows)) }
        return items.filter { $0.kind != .done }.prefix(rows - 1) + [done]
    }

    /// 灵动岛、小组件、锁屏卡的行里只写名字（`TaskName`）的标题：行窄，步骤不接在后面。
    static func title(_ name: TaskName) -> String { name.title.isEmpty ? String(localized: "会话") : name.title }

    /// 点开的是最先问你的那一步的会话，写的是它问的那句。
    static func wait(_ work: CueTally.WaitingWork) -> Wait? {
        work.asking.first.map { Wait(title: title(work.name), detail: $0.awaited?.line ?? String(localized: "等你回答"), open: DeepLink.session($0.id).url) }
    }

    static func wait(_ outage: Outage) -> Wait {
        Wait(title: outage.fault.request, detail: outage.sessions.isEmpty ? nil : String(localized: "停了 \(outage.sessions.count) 件"), open: (outage.sessions.first.map { DeepLink.session($0.id) } ?? .cueSaid).url)
    }
}
