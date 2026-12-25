import CueStore
import Foundation

nonisolated struct RuntimeTimeline {
    struct Work {
        var id: String
        var name: String
        var since: Date
        var runningSince: Date?
        var delegatingSince: Date?
        var began: Date?
        var running = 0
        var delegating = 0
        var unknown = 0
        var agents = 0
        var held = 0
        var pending = 0
        var sessionRefs: [Int] = []

        var kind: CueNow.Item.Kind {
            if running > 0 || pending > 0 { return .running }
            if delegating > 0 { return .delegating }
            return unknown > 0 ? .unconfirmed : .resting
        }
        var moving: Int { held == 0 && (kind == .running || kind == .delegating) ? 1 : 0 }
        var delegated: Int { held == 0 && kind == .delegating ? 1 : 0 }
        var advancing: Int { held == 0 ? 1 : 0 }

        var item: CueNow.Item {
            let start = switch kind {
            case .running: runningSince ?? since
            case .delegating: delegatingSince ?? since
            default: since
            }
            return CueNow.Item(id: id, kind: kind, name: name, since: start, subagents: kind == .delegating ? agents : 0)
        }
    }

    struct Session {
        var agents: Int
        var total: Int
        var advancing = 0
        var contribution: Int { advancing > 0 ? agents : 0 }
    }

    struct Removal {
        var work: Int?
        var running = 0
        var delegating = 0
        var agents = 0
        /// 这件事里不再等你的会话（`Work.held`）
        var held = 0
        var pending = 0
        var unknown = 0
        var startedRunning: Date?
        var startedDelegating: Date?
        var afterRunning: Date?
        var afterDelegating: Date?
        var expiredSessions: [Int] = []

        mutating func merge(_ other: Removal) {
            running += other.running
            delegating += other.delegating
            agents += other.agents
            unknown += other.unknown
            pending += other.pending
            expiredSessions += other.expiredSessions
            startedRunning = [startedRunning, other.startedRunning].compactMap { $0 }.min()
            startedDelegating = [startedDelegating, other.startedDelegating].compactMap { $0 }.min()
        }
    }

    var works: [Work] = []
    var sessions: [Session] = []
    var events: [Date: [Removal]] = [:]
    var dates: ArraySlice<Date> = []
    var tally: CueNow.Tally
    var advancing: Int
    var subagents: Int
    var agentCount = 0
    var unconfirmed = false
    /// 此刻等你的几件：会话的在线记录到期（`runtimeUntil`）就不算它，一件的会话都到期了这件才少一件
    private(set) var waiting: [CueTally.WaitingWork] = []
    var first: CueNow.Wait? { waiting.first.flatMap(CueNow.wait) }
    private let source: CueTally
    private var workSlots: [Int: Int] = [:]
    private var waitSlots: [UUID: Int] = [:]
    /// 手机上此刻各槽位的那一行
    private var shown: [Int: CueNow.Item] = [:]

    /// 排队中的转交这么久没有更新就当作没人接、送达未确认。
    static let unclaimedLimit: TimeInterval = 3 * 60

    init(_ digest: CueDigest, at moment: Speech.Moment) {
        let source = digest.tally
        self.source = source
        tally = CueNow.Tally()
        advancing = source.advancing.count
        subagents = 0
        agentCount = CueAgents.count(in: source.works)
        let counted = Dictionary(uniqueKeysWithValues: CueAgents.sessions(in: source.works).map { ($0.sessionID, $0) })
        var sessionRefs: [String: Int] = [:]
        for work in source.works {
            let index = works.count
            let states = work.sessions
            let name = CueNow.title(work.name)
            let since = states.map(\.stateSince).max() ?? work.leaves.map(\.since).min() ?? work.task.modifiedAt
            let handoffs = work.leaves.flatMap(\.handoffs)
            var entry = Work(id: "task/\(work.id.uuidString)", name: name, since: since)
            for request in handoffs {
                guard let activity = Speech.activity(request, at: moment) else { continue }
                if case .unconfirmed = activity { entry.unknown += 1; continue }
                entry.pending += 1
                let unclaimed = request.modifiedAt + Self.unclaimedLimit
                let due = min(Speech.deadline(request, at: moment) ?? unclaimed, unclaimed)
                events[due, default: []].append(Removal(work: index, pending: 1, unknown: 1))
            }
            for session in states {
                let status = SessionShown(session).status
                let delegating = status == .working(.delegating) ? 1 : 0
                let running = if case .working = status { 1 - delegating } else { 0 }
                let agents = session.runtimeSubagents.count(where: \.isRunning)
                let added = sessionRefs[session.sessionID] == nil
                if added {
                    sessionRefs[session.sessionID] = sessions.count
                    let shared = counted[session.sessionID]
                    sessions.append(Session(agents: shared?.runtimeSubagents.count(where: \.isRunning) ?? 0, total: shared?.activeAgentCount ?? 0))
                }
                let ref = sessionRefs[session.sessionID]!
                entry.sessionRefs.append(ref)
                entry.running += running
                entry.delegating += delegating
                entry.agents += agents
                if running > 0 { entry.began = max(entry.began ?? .distantPast, session.busySince ?? session.stateSince) }
                switch status {
                case .unknown, .offline: entry.unknown += 1
                default: break
                }
                if let due = session.runtimeUntil {
                    let runningSince = running > 0 ? session.busySince ?? session.stateSince : nil
                    let delegatingSince = delegating > 0 ? session.stateSince : nil
                    entry.runningSince = [entry.runningSince, runningSince].compactMap { $0 }.min()
                    entry.delegatingSince = [entry.delegatingSince, delegatingSince].compactMap { $0 }.min()
                    events[due, default: []].append(Removal(
                        work: index, running: running, delegating: delegating, agents: agents, unknown: 1,
                        startedRunning: runningSince, startedDelegating: delegatingSince, expiredSessions: added ? [ref] : []))
                }
            }
            works.append(entry)
        }
        func owner(_ task: UUID?, _ session: SessionState) -> Int? {
            source.works.firstIndex { $0.id == task }
        }
        for waiting in source.waiting {
            let session = waiting.session, index = owner(waiting.task, session)
            if let index { works[index].held += 1 }
            if let due = session.runtimeUntil {
                events[due, default: []].append(Removal(work: index, held: 1))
            }
        }
        for reply in source.replies {
            let index = owner(reply.task, reply.session)
            if let index { works[index].held += 1 }
            if let due = reply.session.runtimeUntil {
                events[due, default: []].append(Removal(work: index, held: 1))
            }
        }
        hold(source)
        for work in works {
            tally.moving += work.moving
            tally.delegating += work.delegated
            if work.held == 0 {
                for ref in work.sessionRefs { sessions[ref].advancing += 1 }
            }
            if work.unknown > 0 { unconfirmed = true }
        }
        subagents = sessions.reduce(0) { $0 + $1.contribution }
        dates = events.keys.sorted()[...]
        freezeTimes()
    }

    private mutating func hold(_ tally: CueTally) {
        waiting = tally.waitingWorks
        self.tally.asks = waiting.count { !$0.asking.isEmpty }
        self.tally.reply = waiting.count - self.tally.asks
    }

    private mutating func freezeTimes() {
        var running: [Int: Date] = [:], delegating: [Int: Date] = [:]
        for date in dates.reversed() {
            var grouped: [Int: Removal] = [:], markers: [Removal] = []
            for removal in events[date]! {
                guard removal.unknown > 0, let work = removal.work else { markers.append(removal); continue }
                if grouped[work] == nil { grouped[work] = removal } else { grouped[work]!.merge(removal) }
            }
            events[date] = grouped.map { work, removal in
                var removal = removal
                removal.afterRunning = running[work]
                removal.afterDelegating = delegating[work]
                running[work] = [running[work], removal.startedRunning].compactMap { $0 }.min()
                delegating[work] = [delegating[work], removal.startedDelegating].compactMap { $0 }.min()
                return removal
            } + markers
        }
    }

    var items: [CueNow.Item] { works.filter { $0.held == 0 }.map(\.item) }

    mutating func decay(visible items: [CueNow.Item]) -> [CueNow.Decay] {
        shown = Dictionary(uniqueKeysWithValues: items.map { ($0.slot, $0) })
        let slots = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.slot) })
        for (index, work) in works.enumerated() { workSlots[index] = slots[work.id] }
        for work in waiting { waitSlots[work.id] = slots[CueNow.row(work).id] }
        var steps: [CueNow.Decay] = []
        while let step = next() { steps.append(step) }
        return steps
    }

    private mutating func next() -> CueNow.Decay? {
        guard let date = dates.popFirst(), let removals = events.removeValue(forKey: date) else { return nil }
        var changed = Set<Int>()
        for removal in removals {
            for ref in removal.expiredSessions {
                let before = sessions[ref].contribution
                sessions[ref].agents = 0
                agentCount -= sessions[ref].total
                sessions[ref].total = 0
                subagents -= before
            }
            guard let index = removal.work else { continue }
            let before = works[index]
            works[index].running -= removal.running
            works[index].delegating -= removal.delegating
            works[index].agents -= removal.agents
            works[index].held -= removal.held
            works[index].pending -= removal.pending
            works[index].unknown += removal.unknown
            if removal.unknown > 0 {
                works[index].runningSince = removal.afterRunning
                works[index].delegatingSince = removal.afterDelegating
            }
            let after = works[index]
            tally.moving += after.moving - before.moving
            tally.delegating += after.delegated - before.delegated
            advancing += after.advancing - before.advancing
            if before.held > 0 && after.held == 0 {
                for ref in after.sessionRefs {
                    let contribution = sessions[ref].contribution
                    sessions[ref].advancing += 1
                    subagents += sessions[ref].contribution - contribution
                }
            }
            changed.insert(index)
        }
        let firstBefore = first
        hold(source.lasting(past: date))
        let items = rows(changed: changed)
        let replaceFirst = first != firstBefore
        return CueNow.Decay(at: date, tally: tally, advancing: advancing, subagents: subagents, items: items, first: replaceFirst ? first : nil, replaceFirst: replaceFirst, agentCount: agentCount)
    }

    /// 等你的行按此刻的先后排进它们还占着的槽位；一件不再等你，它的槽位让给这件在跑（或未确认）的那一行，没有就空出来。
    private mutating func rows(changed: Set<Int>) -> [CueNow.Decay.Change] {
        var changed = changed, items: [CueNow.Decay.Change] = []
        let lasting = waiting.filter { waitSlots[$0.id] != nil }
        for (id, slot) in waitSlots.sorted(by: { $0.value < $1.value }) where !lasting.contains(where: { $0.id == id }) {
            waitSlots[id] = nil
            if let index = works.firstIndex(where: { $0.id == "task/\(id.uuidString)" }) {
                workSlots[index] = slot
                changed.insert(index)
            } else {
                shown[slot] = nil
                items.append(.remove(slot: slot))
            }
        }
        for (work, slot) in zip(lasting, waitSlots.values.sorted()) {
            waitSlots[work.id] = slot
            place(CueNow.row(work), in: slot, &items)
        }
        for index in changed.sorted() where works[index].held == 0 {
            if let slot = workSlots[index] { place(works[index].item, in: slot, &items) }
        }
        return items
    }

    private mutating func place(_ item: CueNow.Item, in slot: Int, _ changes: inout [CueNow.Decay.Change]) {
        var item = item
        item.slot = slot
        guard var moved = shown.updateValue(item, forKey: slot) else { return changes.append(.replace(item)) }
        guard moved != item else { return }
        (moved.kind, moved.since, moved.subagents) = (item.kind, item.since, item.subagents)
        changes.append(moved == item ? .update(slot: slot, kind: item.kind, since: item.since, subagents: item.subagents) : .replace(item))
    }
}

private nonisolated extension CueTally {
    /// 到 `date` 还有在线记录担保的那些会话。
    func lasting(past date: Date) -> CueTally {
        func lasts(_ session: SessionState) -> Bool { session.runtimeUntil.map { $0 > date } ?? true }
        var tally = self
        tally.waiting.removeAll { !lasts($0.session) }
        tally.replies.removeAll { !lasts($0.session) }
        return tally
    }
}
