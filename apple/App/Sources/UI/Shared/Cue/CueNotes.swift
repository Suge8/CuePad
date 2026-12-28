import CueStore
import Foundation

/// 动静里的一行：Cue 自己醒来的一轮，或会话对 Cue 说的一句（`said`）。
nonisolated struct CueNoteRound: Identifiable, Equatable, Sendable {
    let row: CueMessage
    let header: CueWakeHeader?
    let touches: [CueActivity.Touch]

    init(row: CueMessage, lines: [UUID: CueMemoryLine]) {
        let touches = CueActivity.touches(row.tools)
        header = row.wake.map { CueWakeHeader($0, in: row, touches: touches, lines: lines) }
        (self.row, self.touches) = (row, touches)
    }

    var id: UUID { row.id }
    var date: Date { row.createdAt }
    var said: String? { row.author == .known(.session) ? row.text : nil }
    /// 传话的一来一回：会话对 Cue 说的那句，与 Cue 为它去说的，各占一行、不叠
    var relays: Bool { said != nil || header.map { $0.wake.isSessionActivity && $0.places.allSatisfy { $0.kind == nil } } == true }
    /// 为会话说的那句醒来、只看了看的一轮不占一行：那句自己已经在上面
    var isEmpty: Bool { header.map { $0.wake.isSessionActivity && $0.places.isEmpty } ?? touches.isEmpty }

    var outcome: CueActivity.Touch? { CueActivity.outcome(of: touches) }
}

nonisolated struct CueNoteFold: Identifiable, Equatable, Sendable {
    let rounds: [CueNoteRound]

    var id: UUID { rounds[0].id }
    var last: CueNoteRound { rounds[rounds.count - 1] }

    private enum Key: Hashable {
        case place(CueWakeHeader.Target, CueChange.Kind?, ChatMessage.Tools.Kind?, String?)
        case idle
        case own(UUID)

        init(_ round: CueNoteRound) {
            let places = round.header?.places ?? []
            if !round.relays, places.count == 1, places[0].missed == nil {
                self = .place(places[0].target, places[0].kind, round.outcome?.kind, round.outcome?.name)
            } else if round.outcome == nil, round.header?.wake == .idle {
                self = .idle
            } else {
                self = .own(round.id)
            }
        }
    }

    static func folds(_ rounds: [CueNoteRound]) -> [CueNoteFold] {
        var groups: [Key: [CueNoteRound]] = [:]
        for round in rounds { groups[Key(round), default: []].append(round) }
        return groups.values.map(CueNoteFold.init).sorted { ($0.last.date, $0.id.uuidString) < ($1.last.date, $1.id.uuidString) }
    }
}

nonisolated struct CueWakeHeader: Equatable, Sendable {
    enum Target: Hashable, Sendable {
        case session(UUID, sessionID: String?)
        case task(UUID)
        case memory(UUID)
        case schedules
    }

    struct Place: Equatable, Sendable {
        let title: String
        var kind: CueChange.Kind?
        let target: Target
        var missed: CueScheduled.Last?

        /// Cue 动的是不是这一处。名字一样也算：一件任务的各步在这里都写整件的名字（`TaskName`），Cue 对另一步或整件动手，读的人看到的是同一处。
        func isTouched(by touch: CueActivity.Touch) -> Bool {
            let same = switch target {
            case .session(let id, _): touch.session == id
            case .task(let id): touch.task == id
            case .memory, .schedules: false
            }
            return same || touch.name == title
        }
    }

    let wake: CueWake
    let places: [Place]

    init(_ wake: CueWake, in row: CueMessage, touches: [CueActivity.Touch], lines: [UUID: CueMemoryLine]) {
        self.wake = wake
        switch wake {
        case .sessionActivity(let stirs):
            var seen = Set<String>(), places: [Place] = []
            for stir in stirs.reversed() where row.author == .known(.session) || !stir.kind.isSaid {
                guard seen.insert(stir.session ?? stir.task?.uuidString ?? "").inserted else { continue }
                if let id = stir.session {
                    places.append(Place(
                        title: row.name(session: id), kind: stir.kind, target: .session(SessionState.recordID(sessionID: id), sessionID: id)))
                } else if let task = stir.task {
                    places.append(Place(title: row.name(task: task), kind: stir.kind, target: .task(task)))
                }
            }
            // 会话说的那句自己占一行；为它醒来的一轮，要找的是 Cue 去了哪几处
            if places.isEmpty, let done = CueActivity.outcome(of: touches)?.kind, done != .read {
                places = touches.filter { $0.kind == done }.compactMap { touch in touch.target.map { Place(title: touch.name, target: $0) } }
            }
            self.places = places
        case .schedule(let fires):
            places = fires.lazy.compactMap { fire in lines[fire.line].map { (fire, $0) } }.first.map { fire, line in
                let title = SessionProgress.gist(line.text)
                let last = CueScheduled.Last(due: fire.due, at: row.createdAt)
                return [Place(
                    title: fires.count > 1 ? String(localized: "\(title) 等 \(fires.count) 条") : title, target: line.task.map(Target.task) ?? .schedules,
                    missed: last.late ? last : nil)]
            } ?? []
        case .enabled, .message, .idle:
            places = []
        }
    }
}

nonisolated extension CueMessage {
    func name(session: String) -> String { place(session: session)?.name ?? String(localized: "一个会话") }
    func name(task: UUID) -> String { place(task: task)?.name ?? String(localized: "一件任务") }
}

nonisolated extension CuePlace {
    var progress: TaskProgress? { steps.map { TaskProgress(done: $0.done, total: $0.total) } }
}

extension CueChange.Kind {
    var icon: Icon {
        switch self {
        case .settled: .session
        case .waitingForUser: .waiting
        case .failed: .failure
        case .undelivered: .undelivered
        case .done: .complete
        case .stalled: .relayStalled
        case .asked, .told: .said
        }
    }

    /// 会话对 Cue 说的，不是它停下、出事了
    nonisolated var isSaid: Bool { self == .asked || self == .told }

    func isUnresolved(_ status: SessionShown.Status, session: SessionState, since: Date) -> Bool {
        guard session.stateSince <= since else { return false }
        return switch self {
        case .waitingForUser: status == .asking
        case .failed: if case .failed = status { true } else { false }
        case .undelivered: if case .delivery(.failed) = status { true } else { false }
        case .stalled:
            session.stallsAt.map { $0 <= since } ?? false
        case .settled, .done, .asked, .told: false
        }
    }
}

extension CueWake {
    var reason: String {
        switch self {
        case .enabled: String(localized: "刚启用")
        case .message: String(localized: "你发来消息")
        case .idle: String(localized: "空闲时例行查看")
        case .sessionActivity: String(localized: "会话有更新")
        case .schedule: String(localized: "定时到点")
        }
    }

    var icon: Icon {
        switch self {
        case .enabled: .wakeEnabled
        case .message: .wakeMessage
        case .sessionActivity: .wakeActivity
        case .idle: .wakeIdle
        case .schedule: .schedule
        }
    }
}
