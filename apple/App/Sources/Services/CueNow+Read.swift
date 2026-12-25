import CueStore
import Foundation

nonisolated extension CueNow {
    struct Local: Equatable, Sendable {
        var waiting: String?
        var here: String?
    }

    init(_ digest: CueDigest, at moment: Speech.Moment, local: Local) {
        let presence = CuePresence.derive(digest, at: moment)
        let unconfirmed = digest.lastYou.map {
            Speech.trip(said: $0.said, delivered: $0.delivered, reachedServer: $0.reachedServer, host: digest.hostID, at: moment).unconfirmedReason != nil
        } ?? false
        var runtime = RuntimeTimeline(digest, at: moment)
        let items = Self.limited(Self.items(digest, works: runtime.items, at: moment.now)).enumerated().map { index, item in
            var item = item
            item.slot = index
            return item
        }
        let host = digest.hostName ?? MacAgents.unnamed
        let agentCount = runtime.agentCount
        let finished = digest.tally.replies.map(\.session.yourStop.since) + digest.done.compactMap(\.task.completedAt)
        self.init(
            name: digest.name, cue: Self.brain(presence, digest: digest, local: local, at: moment.now),
            tally: runtime.tally, advancing: runtime.advancing, subagents: runtime.subagents, items: items,
            first: digest.tally.waiting.first.map(Self.wait), at: moment.now,
            elsewhere: digest.enabled && local.here != nil && digest.hostID != local.here ? String(localized: "在「\(host)」上运行") : nil,
            decay: runtime.decay(visible: items), unconfirmed: runtime.unconfirmed || presence.isUnconfirmed || unconfirmed || (!digest.hostOnline && digest.state?.state.isWorking == true), cueUntil: digest.hostUntil, agentCount: agentCount,
            lingersUntil: finished.max().map { $0.addingTimeInterval(Self.doneWindow) })
    }

    static func newest(_ digest: CueDigest, at moment: Speech.Moment) -> Item? {
        let started = RuntimeTimeline(digest, at: moment).works.filter { $0.held == 0 && $0.kind == .running }.map { work in
            var item = work.item
            item.since = work.began ?? item.since
            return item
        }
        return (items(digest, works: started, at: moment.now).filter { $0.kind == .asks || $0.kind == .running }).max { $0.since < $1.since }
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

    private static func items(_ digest: CueDigest, works: [Item], at now: Date) -> [Item] {
        let asks = digest.tally.waiting.map { Item(id: $0.id, kind: .asks, name: title($0.name), since: $0.session.yourStop.since, subagents: 0) }
        let replies = digest.tally.replies.map { reply in
            Item(id: reply.id, kind: .reply, name: title(reply.name), since: reply.session.yourStop.since, subagents: 0, stop: stop(of: reply.session))
        }
        let done = digest.done.compactMap { item in
            item.task.completedAt.map { Item(id: "done/\(item.id.uuidString)", kind: .done, name: title(item.name), since: $0, subagents: 0) }
        }.filter { $0.isFresh(at: now) }
        return Item.Kind.allCases.flatMap { kind in (asks + replies + works + done).filter { $0.kind == kind } }
    }

    private static func stop(of session: SessionState) -> String? {
        switch SessionShown(session).status {
        case .failed(let failure): failure.rawValue
        case .interrupted: Item.interrupted
        default: nil
        }
    }

    static func limited(_ items: [Item]) -> [Item] {
        guard items.count > itemLimit, let done = items.first(where: { $0.kind == .done }) else { return Array(items.prefix(itemLimit)) }
        return items.filter { $0.kind != .done }.prefix(itemLimit - 1) + [done]
    }

    /// 灵动岛、小组件、锁屏卡的行里只写名字（`TaskName`）的标题：行窄，步骤不接在后面。
    static func title(_ name: TaskName) -> String { name.title.isEmpty ? String(localized: "会话") : name.title }

    static func wait(_ wait: CueTally.Wait) -> Wait {
        let state = wait.session
        let question = state.question?.text.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) }
        return Wait(
            title: title(wait.name), detail: question.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "在等你回答"), open: DeepLink.session(state.id).url)
    }
}
