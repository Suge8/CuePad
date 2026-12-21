import CueStore
import Foundation

nonisolated struct SessionRailData: Equatable, Sendable {
    struct Waiting: Equatable, Sendable {
        let agent: SessionListItem
        let work: UUID
        let deciding: Bool
        let cache: ChatMessage.Tools.Cache?
    }

    /// 等你的会话，一件挨着一件（`CueTally.waitingWorks`）
    var waiting: [Waiting]
    var advancing: [SessionListItem]

    /// 等你的件数：会话条等你分组的标题、手机底栏的角标写它，同看板的列头、Cue 的页头
    var waitingCount: Int { Set(waiting.map(\.work)).count }

    static func read(from store: isolated CueStore) throws -> Self {
        let tally = try store.cueTally()
        let waiting = tally.waitingWorks.flatMap { work in work.asking.map { (work.id, $0, true) } + work.replies.map { (work.id, $0, false) } }
        var seen = Set(waiting.map(\.1.sessionID))
        let advancing = tally.works.flatMap(\.sessions)
            .sorted { ($0.stateSince, $0.sessionID) > ($1.stateSince, $1.sessionID) }
            .filter { seen.insert($0.sessionID).inserted }
        let items = try store.sessionItems(sessionIDs: waiting.map(\.1.sessionID) + advancing.map(\.sessionID))
        let caches = try store.latestCaches(in: waiting.map(\.1.sessionID))
        return Self(
            waiting: waiting.map { work, session, deciding in
                Waiting(agent: items[session.sessionID]!, work: work, deciding: deciding, cache: caches[session.sessionID])
            },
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

        /// 项目底下合成一行的单位：归一件任务的按任务，没有任务的是它自己（顶上等你的卡按 `CueTally.waitingWorks` 合）。
        var key: String { task.map { "task/\($0.id)" } ?? "session/\(session.sessionID)" }

        init(_ value: SessionListItem, pulse: BoardPulse, wait: Wait?, cache: ChatMessage.Tools.Cache? = nil, at moment: Speech.Moment) {
            session = pulse.session ?? value.state
            name = TaskName(value.task, session: session.title(renamedBy: value.rename, at: moment)).or(place: session.place(in: value.project))
            task = value.task
            self.pulse = pulse
            self.wait = wait
            self.cache = cache
        }
    }

    let waiting: [Item]
    let advancing: [Item]
    /// 顶上等你的卡：一件一张（`CueTally.waitingWorks`），几步都在等你时同一张里各一行（`RailWaitCard`），按最先等你的那一步排。
    let waitCards: [WaitCard]

    struct WaitCard: Identifiable, Equatable {
        let id: UUID
        var items: [Item]
    }

    var byProject: [UUID: [Item]] { Dictionary(grouping: advancing) { $0.session.projectID ?? Project.defaultID } }

    /// 会话条上从上到下的次序：等你的卡，再按项目的次序排各项目底下在做的。
    func ordered(in projects: [Project]) -> [Item] {
        let byProject = byProject
        return waiting + projects.flatMap { byProject[$0.id] ?? [] }
    }

    init(_ data: SessionRailData, pulse: (SessionListItem) -> BoardPulse, at moment: Speech.Moment) {
        let waiting = data.waiting.map { Item($0.agent, pulse: pulse($0.agent), wait: $0.deciding ? .asks : .left, cache: $0.cache, at: moment) }
        self.waiting = waiting
        waitCards = zip(data.waiting.map(\.work), waiting).reduce(into: []) { cards, pair in
            if cards.last?.id == pair.0 { cards[cards.count - 1].items.append(pair.1) } else { cards.append(WaitCard(id: pair.0, items: [pair.1])) }
        }
        advancing = data.advancing.map { Item($0, pulse: pulse($0), wait: nil, at: moment) }.enumerated().sorted {
            let left = $0.element.pulse, right = $1.element.pulse
            return (left.tier, left.shown?.rank ?? 0, $0.offset) < (right.tier, right.shown?.rank ?? 0, $1.offset)
        }.map(\.element)
    }
}
