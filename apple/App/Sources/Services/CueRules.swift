import CueStore
import CueText
import Foundation

nonisolated enum CuePresence: Equatable, Sendable {
    case disabled
    case asleep
    case unconfirmed(String)
    case idle
    case sending
    case working(WorkState, detail: String?, step: CueActivity.Touch?)
    case unreachable(String)

    static func derive(_ digest: CueDigest, at moment: Speech.Moment) -> CuePresence {
        guard digest.enabled else { return .disabled }
        if !digest.hostOnline && moment.hears(digest.hostID) { return .asleep }
        if digest.remoteOff, !moment.isLocal(digest.hostID) {
            return .unreachable(String(localized: "「\(digest.hostName ?? MacAgents.unnamed)」已关闭手机遥控"))
        }
        let work = digest.state?.runtimeState.known
        let trip = digest.lastYou.map { Speech.trip(delivered: $0.delivered, reachedServer: $0.reachedServer, host: digest.hostID, at: moment) }
        // 它正忙着别的：照写它在做什么，话还没读到由水滴说
        if trip?.inTransit == true, work?.isWorking != true { return .sending }
        if !digest.hostOnline { return .unconfirmed(String(localized: "状态未确认")) }
        // 「送达」「在忙」「歇着」是几条各自同步的记录，先后不定；话在它手里、还没答，它就是在想，不等「在忙」那条到
        let rest = digest.lastYou?.owed == true ? CuePresence.working(.thinking, detail: nil, step: nil) : .idle
        guard let state = digest.state else { return rest }
        guard let work else { return .unconfirmed(String(localized: "状态未确认")) }
        if work == .error { return .unreachable(state.detail ?? String(localized: "\(digest.name) 无法启动")) }
        return work.isWorking ? .working(work, detail: state.detail, step: state.step) : rest
    }

    /// 对话里最后那句已经在它手里、还没答（`CueThread.owed`）：对话与这里各读各的，对话先读到就按它的，不等这边。
    /// 等的话气泡先落下、小人晚几帧才来，对话先往下让、再往上顶
    func caughtUp(owed: Bool) -> CuePresence { self == .sending && owed ? .working(.thinking, detail: nil, step: nil) : self }

    var isUnconfirmed: Bool { if case .unconfirmed = self { true } else { false } }

    /// 说给它的话此刻到不了、或说不准
    var isAway: Bool {
        switch self {
        case .asleep, .unconfirmed, .unreachable: true
        case .disabled, .idle, .sending, .working: false
        }
    }

    var isUnreachable: Bool { if case .unreachable = self { true } else { false } }

    var isUsingTool: Bool { if case .working(.tool, _, _) = self { true } else { false } }

    var shown: SessionShown? {
        switch self {
        case .sending: SessionShown(status: .delivery(.inTransit(.sending)))
        case .working(let state, _, _): SessionShown(status: .working(state))
        case .disabled, .asleep, .unconfirmed, .idle, .unreachable: nil
        }
    }

    var progress: String? {
        guard case .working(_, let detail, let step) = self else { return nil }
        return step.map(CueActivity.line) ?? detail.flatMap(SessionProgress.action).map(SessionProgress.gist) ?? shown?.label
    }

    func line(host: String, ranBefore: Bool) -> String? {
        switch self {
        case .disabled: ranBefore ? String(localized: "已停用") : String(localized: "未启用")
        case .asleep: String(localized: "「\(host)」离线")
        case .unconfirmed(let reason): reason
        case .unreachable(let reason): reason
        case .idle, .sending, .working: nil
        }
    }
}

nonisolated struct CueDigest: Equatable, Sendable {
    var name: String
    var enabled: Bool
    var hostID: String?
    var hostName: String?
    var tally: CueTally
    var unread: Int
    var hostUntil: Date?
    var hostOnline: Bool { hostUntil != nil }
    /// Cue 所在的 Mac 关了手机遥控（`RemoteControl`）：别的设备上对它说的话它收不到。
    var remoteOff = false
    var lastYou: LastYou?
    /// 你最后说的那句有着落了（`CueStore.cueTalkSettled`）
    var settled = false
    var state: CueState?
    var woke: Woke?
    var done: [CueBoardItem]
    var duty = CueDuty.off

    static let empty = CueDigest(
        name: CueProfile.defaultName, enabled: false, hostID: nil, hostName: nil, tally: .empty, unread: 0, hostUntil: nil,
        lastYou: nil, state: nil, woke: nil, done: [])

    struct Woke: Equatable, Sendable {
        var at: Date
        var text: String
        var sessions: [String]?
    }

    struct LastYou: Equatable, Sendable {
        var id: UUID?
        var delivered: Date?
        var reachedServer: Bool
        /// 交到它手里了，还没答（`CueStore.cueMessagesUnanswered`）：答了话、只做事没说话、出错、被打断退回来，都不算
        var owed: Bool

        static func read(from store: isolated CueStore) throws -> LastYou? {
            guard let last = try store.cueLastYou() else { return nil }
            let owed = try last.delivered != nil && last.id.map(store.cueMessagesUnanswered(since: last.said).contains) == true
            return LastYou(id: last.id, delivered: last.delivered, reachedServer: last.reachedServer, owed: owed)
        }
    }

    static func read(from store: isolated CueStore) throws -> CueDigest {
        try read(from: store, tally: try store.cueTally(), done: try store.tasksDoneByDay())
    }

    static func read(from store: isolated CueStore, tally: CueTally, done: DoneByDay) throws -> CueDigest {
        let profile = try store.cueProfile()
        return CueDigest(
            name: profile?.name ?? CueProfile.defaultName,
            enabled: profile?.activeHost != nil,
            hostID: profile?.hostID,
            hostName: try profile?.hostID.map { try store.macAgents(on: $0).shownName },
            tally: tally,
            unread: try store.cueUnread().count,
            hostUntil: try profile?.activeHost.flatMap { try store.macOnlineUntil($0) },
            remoteOff: try profile?.activeHost.map { try store.remoteOffMac($0) != nil } ?? false,
            lastYou: try LastYou.read(from: store),
            settled: try store.cueTalkSettled(),
            state: try store.cueState(),
            woke: try store.cueWaking().map { row in
                var seen = Set<String>()
                let sessions: [String]? = if case .sessionActivity(let stirs)? = row.wake {
                    stirs.compactMap(\.session).filter { seen.insert($0).inserted }
                } else { nil }
                return Woke(at: row.createdAt, text: Self.woke(row), sessions: sessions)
            },
            done: try store.boardItems(done.recent.filter { ($0.completedAt ?? .distantPast) >= done.today && TaskBoard.Column.of($0, in: tally) == .done }),
            duty: try store.cueDuty())
    }

    private static func woke(_ row: CueMessage) -> String {
        switch row.wake! {
        case .message: return String(localized: "正在回复你")
        case .idle: return String(localized: "例行查看")
        case .schedule: return String(localized: "定时到点")
        case .enabled: return String(localized: "刚启用")
        case .sessionActivity(let stirs):
            var seen = Set<String>()
            let sessions = stirs.filter { $0.session.map { seen.insert($0).inserted } ?? false }
            guard let first = sessions.first else { return String(localized: "有任务完成") }
            let name = row.name(session: first.session!)
            return sessions.count > 1 ? String(localized: "由 \(name) 等 \(sessions.count) 处触发") : String(localized: "由 \(name) 触发")
        }
    }

}

nonisolated struct CueFlight: Equatable, Sendable {
    enum Direction: Sendable {
        case wake
        case relay
    }

    let direction: Direction
    let at: Date
    let ends: [RelayEnd]

    private static let spoken: Set<DeliveryMode> = [.send, .answer]

    struct Handed: Equatable, Sendable {
        let at: Date
        let end: RelayEnd

        static func read(from store: isolated CueStore) throws -> [Handed] {
            let said = try store.cueRequests(spoken).compactMap { request in
                request.target.ref.map { Handed(at: request.createdAt, end: RelayEnd(session: $0, task: request.cardID)) }
            }
            let opened = try store.cueOpenedSessions().map { Handed(at: $0.at, end: RelayEnd(session: $0.session, task: $0.card, opens: true)) }
            return said + opened
        }
    }

    struct Facts: Equatable, Sendable {
        var handed: [Handed]

        static func read(from store: isolated CueStore) throws -> Facts { Facts(handed: try Handed.read(from: store)) }

        func flight(after seen: Date?) -> CueFlight? {
            let fresh = handed.filter { $0.at > seen ?? .distantPast }.sorted { $0.at > $1.at }
            return fresh.first.map { CueFlight(direction: .relay, at: $0.at, ends: fresh.map(\.end)) }
        }

        var latest: Date? { handed.map(\.at).max() }
    }
}


