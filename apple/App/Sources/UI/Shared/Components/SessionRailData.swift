import CueStore
import Foundation

nonisolated struct SessionRailData: Equatable, Sendable {
    struct Waiting: Equatable, Sendable {
        let agent: SessionListItem
        let deciding: Bool
        let cache: ChatMessage.Tools.Cache?
    }

    var waiting: [Waiting]
    var advancing: [SessionListItem]

    static func read(from store: isolated CueStore) throws -> Self {
        let tally = try store.cueTally()
        let asking = tally.waiting.map(\.session).sorted { ($0.stateSince, $0.sessionID) < ($1.stateSince, $1.sessionID) }
        let waiting = asking + tally.replies.map(\.session)
        var seen = Set(waiting.map(\.sessionID))
        let advancing = tally.works.flatMap(\.sessions)
            .sorted { ($0.stateSince, $0.sessionID) > ($1.stateSince, $1.sessionID) }
            .filter { seen.insert($0.sessionID).inserted }
        let items = try store.sessionItems(sessionIDs: waiting.map(\.sessionID) + advancing.map(\.sessionID))
        let decisions = Set(asking.map(\.sessionID))
        let caches = try store.latestCaches(in: waiting.map(\.sessionID))
        return Self(
            waiting: waiting.map { Waiting(agent: items[$0.sessionID]!, deciding: decisions.contains($0.sessionID), cache: caches[$0.sessionID]) },
            advancing: advancing.map { items[$0.sessionID]! })
    }
}

struct SessionRailRows {
    nonisolated struct Item: Identifiable, Equatable {
        let session: SessionState
        let name: TaskName
        let task: SessionTask?
        let pulse: BoardPulse
        let wait: Wait?
        var cache: ChatMessage.Tools.Cache?
        var id: String { session.sessionID }

        /// 等你一组里的：在问你，或停下来留给你
        enum Wait { case asks, left }

        /// 会话条上合成一行（一张卡）的单位：归一件任务的按任务，没有任务的是它自己。
        var key: String { task.map { "task/\($0.id)" } ?? "session/\(session.sessionID)" }

        init(_ value: SessionListItem, pulse: BoardPulse, wait: Wait?, cache: ChatMessage.Tools.Cache? = nil, at moment: Speech.Moment) {
            session = pulse.session ?? value.state
            name = TaskName(value.task, session: session.title(renamedBy: value.rename, at: moment))
            task = value.task
            self.pulse = pulse
            self.wait = wait
            self.cache = cache
        }
    }

    let waiting: [Item]
    let advancing: [Item]

    /// 顶上等你的卡：一件任务一张，几步都在问你时同一张里各一行（`RailWaitCard`），按最先等你的那一步排。
    struct WaitCard: Identifiable, Equatable {
        var items: [Item]
        var id: String { items[0].key }
    }

    var waitCards: [WaitCard] {
        waiting.reduce(into: []) { cards, item in
            if let index = cards.firstIndex(where: { $0.id == item.key }) { cards[index].items.append(item) } else { cards.append(WaitCard(items: [item])) }
        }
    }

    var byProject: [UUID: [Item]] { Dictionary(grouping: advancing) { $0.session.projectID ?? Project.defaultID } }

    /// 会话条上从上到下的次序：等你的卡，再按项目的次序排各项目底下在做的。
    func ordered(in projects: [Project]) -> [Item] {
        let byProject = byProject
        return waiting + projects.flatMap { byProject[$0.id] ?? [] }
    }

    init(_ data: SessionRailData, pulse: (SessionListItem) -> BoardPulse, at moment: Speech.Moment) {
        waiting = data.waiting.map { Item($0.agent, pulse: pulse($0.agent), wait: $0.deciding ? .asks : .left, cache: $0.cache, at: moment) }
        advancing = data.advancing.map { Item($0, pulse: pulse($0), wait: nil, at: moment) }.enumerated().sorted {
            let left = $0.element.pulse, right = $1.element.pulse
            return (left.tier, left.shown?.rank ?? 0, $0.offset) < (right.tier, right.shown?.rank ?? 0, $1.offset)
        }.map(\.element)
    }
}
