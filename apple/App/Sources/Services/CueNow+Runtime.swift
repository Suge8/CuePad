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
        /// 等你的件数里少的（`CueNow.Tally`）；负的是多出来的：一件里在问的那步不算了、留给你的还在，它从"在问"挪到"新回复"
        var asks = 0
        var reply = 0
        /// 这件事里不再等你的会话（`Work.held`）
        var held = 0
        var pending = 0
        var visible: String?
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
    var waiting: [(until: Date?, value: CueNow.Wait)] = []
    var firstIndex = 0
    var workSlots: [Int: Int] = [:]
    var shownIDs: [Int: String] = [:]

    /// 排队中的转交这么久没有更新就当作没人接、送达未确认。
    static let unclaimedLimit: TimeInterval = 3 * 60

    init(_ digest: CueDigest, at moment: Speech.Moment) {
        let source = digest.tally
        tally = CueNow.Tally()
        advancing = source.advancing.count
        subagents = 0
        agentCount = CueAgents.count(in: source.works)
        let counted = Dictionary(uniqueKeysWithValues: CueAgents.sessions(in: source.works).map { ($0.sessionID, $0) })
        var sessionRefs: [String: Int] = [:]
        for work in source.works {
            let index = works.count
            let states = work.sessions
            let name = CueNow.title(work.name), since: Date, handoffs: [DeliveryRequest]
            switch work {
            case .task(let item):
                since = states.map(\.stateSince).max() ?? item.leaves.map(\.since).min() ?? item.task.modifiedAt
                handoffs = item.leaves.flatMap(\.handoffs)
            case .session(let session):
                since = session.stateSince
                handoffs = []
            }
            var entry = Work(id: work.id, name: name, since: since)
            for request in handoffs {
                guard let activity = Speech.activity(request, at: moment) else { continue }
                if case .unconfirmed = activity { entry.unknown += 1; continue }
                entry.pending += 1
                let unclaimed = request.modifiedAt + Self.unclaimedLimit
                let due = min(Speech.deadline(request) ?? unclaimed, unclaimed)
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
            source.works.firstIndex { CueTally.holds($0, task: task, session: session.sessionID) }
        }
        for waiting in source.waiting {
            let session = waiting.session, index = owner(waiting.task, session)
            if let index { works[index].held += 1 }
            if let due = session.runtimeUntil {
                events[due, default: []].append(Removal(work: index, held: 1, visible: waiting.id))
            }
        }
        for reply in source.replies {
            let index = owner(reply.task, reply.session)
            if let index { works[index].held += 1 }
            if let due = reply.session.runtimeUntil {
                events[due, default: []].append(Removal(work: index, held: 1, visible: reply.id))
            }
        }
        for work in source.waitingWorks { count(work) }
        for work in works {
            tally.moving += work.moving
            tally.delegating += work.delegated
            if work.held == 0 {
                for ref in work.sessionRefs { sessions[ref].advancing += 1 }
            }
            if work.unknown > 0 { unconfirmed = true }
        }
        subagents = sessions.reduce(0) { $0 + $1.contribution }
        waiting = source.waiting.map { ($0.session.runtimeUntil, CueNow.wait($0)) }
        dates = events.keys.sorted()[...]
        freezeTimes()
    }

    /// 等你按件数（`CueTally.waitingWorks`）：一件里还有会话在问就算"在问"，只剩留给你的算"新回复"；会话的在线记录到期就不算它（`runtimeUntil`），
    /// 一件的会话都到期了这件才少一件。
    private mutating func count(_ work: CueTally.WaitingWork) {
        func until(_ sessions: [SessionState]) -> Date { sessions.map { $0.runtimeUntil ?? .distantFuture }.max() ?? .distantPast }
        let asks = until(work.asking), replies = until(work.replies)
        if asks > .distantPast {
            tally.asks += 1
            if asks < .distantFuture { events[asks, default: []].append(Removal(asks: 1, reply: replies > asks ? -1 : 0)) }
        } else {
            tally.reply += 1
        }
        if replies > asks, replies < .distantFuture { events[replies, default: []].append(Removal(reply: 1)) }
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
        let visible = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.slot) })
        shownIDs = Dictionary(uniqueKeysWithValues: items.map { ($0.slot, $0.id) })
        for (index, work) in works.enumerated() {
            if let slot = visible[work.id] { workSlots[index] = slot }
        }
        for removals in events.values {
            for removal in removals {
                guard let work = removal.work, let id = removal.visible, let slot = visible[id] else { continue }
                workSlots[work] = min(workSlots[work] ?? slot, slot)
            }
        }
        var steps: [CueNow.Decay] = []
        while let step = next(visible: visible) { steps.append(step) }
        return steps
    }

    private mutating func next(visible: [String: Int]) -> CueNow.Decay? {
        guard let date = dates.popFirst(), let removals = events.removeValue(forKey: date) else { return nil }
        var changed = Set<Int>(), items: [CueNow.Decay.Change] = []
        for removal in removals {
            tally.asks -= removal.asks
            tally.reply -= removal.reply
            for ref in removal.expiredSessions {
                let before = sessions[ref].contribution
                sessions[ref].agents = 0
                agentCount -= sessions[ref].total
                sessions[ref].total = 0
                subagents -= before
            }
            if let id = removal.visible, let index = visible[id] {
                items.append(.remove(slot: index))
                shownIDs[index] = nil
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
            if workSlots[index] != nil { changed.insert(index) }
        }
        for index in changed.sorted() {
            let work = works[index]
            guard work.held == 0, let slot = workSlots[index] else { continue }
            if shownIDs[slot] == work.id {
                items.append(.update(slot: slot, kind: work.kind, since: work.item.since, subagents: work.item.subagents))
            } else {
                var item = work.item
                item.slot = slot
                items.append(.replace(item))
                shownIDs[slot] = work.id
            }
        }
        let beforeFirst = firstIndex
        while firstIndex < waiting.count, let until = waiting[firstIndex].until, until <= date { firstIndex += 1 }
        let first = firstIndex < waiting.count ? waiting[firstIndex].value : nil
        return CueNow.Decay(at: date, tally: tally, advancing: advancing, subagents: subagents, items: items, first: beforeFirst == firstIndex ? nil : first, replaceFirst: beforeFirst != firstIndex, agentCount: agentCount)
    }
}
