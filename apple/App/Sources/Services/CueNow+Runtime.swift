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
        /// 停在断了的源头上（算在 `running` 里）；还有别的会话在跑时不写
        var halt: Fault.Kind?
        var halted = 0
        /// 这件在等你：写在等你那一行里，不另算一件在做的
        var held = false
        var pending = 0
        var sessionRefs: [Int] = []

        var kind: CueNow.Item.Kind {
            if running > 0 || pending > 0 { return .running }
            if delegating > 0 { return .delegating }
            return unknown > 0 ? .unconfirmed : .resting
        }
        var moving: Int { !held && kind.isMoving ? 1 : 0 }
        var delegated: Int { !held && kind == .delegating ? 1 : 0 }

        var item: CueNow.Item {
            let start = switch kind {
            case .running: runningSince ?? since
            case .delegating: delegatingSince ?? since
            default: since
            }
            return CueNow.Item(id: id, kind: kind, name: name, since: start, subagents: kind == .delegating ? agents : 0, stop: kind == .running && running == halted ? halt?.rawValue : nil)
        }
    }

    struct Session {
        var agents: Int
        var total: Int
        var advancing = 0
        var contribution: Int { advancing > 0 ? agents : 0 }
    }

    struct Removal {
        var work: Int
        var running = 0
        var delegating = 0
        var agents = 0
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
    let advancing: Int
    var subagents: Int
    var agentCount = 0
    var unconfirmed = false
    /// 等你的几件。不随在线记录到期（`runtimeUntil`）变：Mac 睡着了，停下来等你的还是等你
    let waiting: [CueTally.WaitingWork]
    /// 断了、要他动手的几处，一处算一件等你
    let outages: [Outage]
    var first: CueNow.Wait? { outages.first.map(CueNow.wait) ?? waiting.first.flatMap(CueNow.wait) }

    init(_ digest: CueDigest, at moment: Speech.Moment) {
        let source = digest.tally
        let all = source.waitingWorks
        waiting = all.filter { !$0.later }
        outages = source.outages
        tally = CueNow.Tally()
        tally.asks = waiting.count { !$0.asking.isEmpty }
        tally.reply = waiting.count - tally.asks
        tally.asks += outages.count
        advancing = source.advancing.count
        let held = Set(all.map(\.id))
        subagents = 0
        agentCount = CueAgents.count(in: source.works)
        let counted = Dictionary(uniqueKeysWithValues: CueAgents.sessions(in: source.works).map { ($0.sessionID, $0) })
        var sessionRefs: [String: Int] = [:]
        for work in source.works {
            let index = works.count
            let states = work.sessions
            let name = CueNow.title(work.name)
            let since = states.map(\.stateSince).max() ?? work.leaves.map(\.since).min() ?? work.task.edited
            let handoffs = work.leaves.flatMap(\.handoffs)
            var entry = Work(id: CueNow.Item.id(task: work.id), name: name, since: since, held: held.contains(work.id))
            for request in handoffs {
                guard let activity = Speech.activity(request, at: moment) else { continue }
                if case .unconfirmed = activity { entry.unknown += 1; continue }
                entry.pending += 1
                if let due = Speech.lapse(request, at: moment) { events[due, default: []].append(Removal(work: index, pending: 1, unknown: 1)) }
            }
            for session in states {
                // 停下来等你的到期了也不变，在跑的没了音信：到点变成什么与到点重读是同一个推导
                let status = SessionShown(session, cue: digest.duty).status, lost = SessionShown(session.lapsed, cue: digest.duty).status == .unknown
                let delegating = status == .working(.delegating) ? 1 : 0
                let running = switch status {
                case .working: 1 - delegating
                case .halted: 1
                default: 0
                }
                if case .halted(let fault, _) = status { (entry.halt, entry.halted) = (fault.kind, entry.halted + 1) }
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
                if status == .unknown { entry.unknown += 1 }
                if let due = session.runtimeUntil, lost || agents > 0 {
                    let runningSince = running > 0 ? session.busySince ?? session.stateSince : nil
                    let delegatingSince = delegating > 0 ? session.stateSince : nil
                    entry.runningSince = [entry.runningSince, runningSince].compactMap { $0 }.min()
                    entry.delegatingSince = [entry.delegatingSince, delegatingSince].compactMap { $0 }.min()
                    events[due, default: []].append(Removal(
                        work: index, running: running, delegating: delegating, agents: agents, unknown: lost ? 1 : 0,
                        startedRunning: runningSince, startedDelegating: delegatingSince, expiredSessions: added ? [ref] : []))
                }
            }
            works.append(entry)
        }
        for work in works {
            tally.moving += work.moving
            tally.delegating += work.delegated
            if !work.held {
                for ref in work.sessionRefs { sessions[ref].advancing += 1 }
            }
            if work.unknown > 0 { unconfirmed = true }
        }
        subagents = sessions.reduce(0) { $0 + $1.contribution }
        dates = events.keys.sorted()[...]
        freezeTimes()
    }

    private mutating func freezeTimes() {
        var running: [Int: Date] = [:], delegating: [Int: Date] = [:]
        for date in dates.reversed() {
            var grouped: [Int: Removal] = [:]
            for removal in events[date]! {
                if grouped[removal.work] == nil { grouped[removal.work] = removal } else { grouped[removal.work]!.merge(removal) }
            }
            events[date] = grouped.map { work, removal in
                var removal = removal
                removal.afterRunning = running[work]
                removal.afterDelegating = delegating[work]
                running[work] = [running[work], removal.startedRunning].compactMap { $0 }.min()
                delegating[work] = [delegating[work], removal.startedDelegating].compactMap { $0 }.min()
                return removal
            }
        }
    }

    var items: [CueNow.Item] { works.filter { !$0.held }.map(\.item) }

    /// 手机上那几行之后会怎么变：在跑的那几件各自到在线记录过期时改成未确认，槽位不动。
    mutating func decay(visible items: [CueNow.Item]) -> [CueNow.Decay] {
        var shown = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) }), steps: [CueNow.Decay] = []
        while let date = dates.popFirst() {
            let rows = expire(events.removeValue(forKey: date)!).compactMap { work -> CueNow.Decay.Change? in
                var item = work.item
                guard !work.held, let was = shown[item.id] else { return nil }
                item.slot = was.slot
                guard item != was else { return nil }
                shown[item.id] = item
                return .update(slot: item.slot, kind: item.kind, since: item.since, subagents: item.subagents)
            }
            steps.append(CueNow.Decay(at: date, tally: tally, advancing: advancing, subagents: subagents, items: rows, agentCount: agentCount))
        }
        return steps
    }

    /// 这一刻到期的几样收掉，交回变了的那几件。
    private mutating func expire(_ removals: [Removal]) -> [Work] {
        for removal in removals {
            for ref in removal.expiredSessions {
                let before = sessions[ref].contribution
                sessions[ref].agents = 0
                agentCount -= sessions[ref].total
                sessions[ref].total = 0
                subagents -= before
            }
            let before = works[removal.work]
            works[removal.work].running -= removal.running
            works[removal.work].delegating -= removal.delegating
            works[removal.work].agents -= removal.agents
            works[removal.work].pending -= removal.pending
            works[removal.work].unknown += removal.unknown
            works[removal.work].runningSince = removal.afterRunning
            works[removal.work].delegatingSince = removal.afterDelegating
            tally.moving += works[removal.work].moving - before.moving
            tally.delegating += works[removal.work].delegated - before.delegated
        }
        return Set(removals.map(\.work)).sorted().map { works[$0] }
    }
}
