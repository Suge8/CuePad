import CueStore
import Foundation

/// 从 Cue 页点得开的一处。
nonisolated enum CueTarget: Hashable, Sendable {
    case session(UUID, sessionID: String?)
    case task(UUID)
    case memory(UUID)
    case schedules

    /// Cue 动过的一处点开去哪：有会话去会话，没有的去记忆、任务。
    init?(task: UUID?, session: UUID?, memory: UUID?) {
        if let session { self = .session(session, sessionID: nil) } else if let memory { self = .memory(memory) } else if let task { self = .task(task) } else { return nil }
    }
}

/// 动静里的一件事：Cue 自己醒来的几轮里最近一次写到它时，它到了哪。
nonisolated struct CueMatter: Identifiable, Equatable, Sendable {
    enum ID: Hashable, Sendable {
        case task(UUID), session(UUID), memory(UUID), named(String)
    }

    /// 这一句说的那一停：哪条会话（不知道的不分是哪一步），在写它的那一轮做完之前。之后又停下的，是另一停。
    struct Left: Equatable, Sendable {
        let session: UUID?
        let until: Date

        func covers(_ session: SessionState) -> Bool { session.stateSince <= until && (self.session.map { $0 == session.id } ?? true) }
    }

    let id: ID
    let title: String
    let said: String
    let at: Date
    let project: UUID?
    let target: CueTarget?
    /// 留给他的、出了错的才有
    let left: Left?
}

/// 一段动静：一件事一行，按最近写到的先后。会话之间传的话、Cue 只看了看或让它接着做的不在内，那几条会话里看得到。
nonisolated struct CueNotes: Identifiable, Equatable, Sendable {
    let id: UUID
    let date: Date
    private(set) var matters: [CueMatter]

    init?(_ message: CueMessage, homes: [UUID: TaskHome], lines: [UUID: CueMemoryLine]) {
        id = message.id
        date = message.createdAt
        matters = []
        for matter in Self.matters(message, homes: homes, lines: lines) { put(matter) }
        if matters.isEmpty { return nil }
    }

    var end: Date { matters.last?.at ?? date }

    mutating func add(_ later: CueNotes) { for matter in later.matters { put(matter) } }

    /// Cue 紧接着就说了这件事：那句话里都有，不再占一行。
    func dropping(_ task: UUID) -> CueNotes? { only { $0.id != .task(task) } }

    func only(_ kept: (CueMatter) -> Bool) -> CueNotes? {
        var notes = self
        notes.matters.removeAll { !kept($0) }
        return notes.matters.isEmpty ? nil : notes
    }

    private mutating func put(_ matter: CueMatter) {
        matters.removeAll { $0.id == matter.id }
        matters.append(matter)
    }

    private static func matters(_ message: CueMessage, homes: [UUID: TaskHome], lines: [UUID: CueMemoryLine]) -> [CueMatter] {
        func matter(_ title: String, _ said: String, task: UUID? = nil, session: UUID? = nil, memory: UUID? = nil, left: Bool = false, target: CueTarget?) -> CueMatter {
            let home = (task ?? session).flatMap { homes[$0] }
            let id: CueMatter.ID = home.map { .task($0.task) } ?? task.map(CueMatter.ID.task) ?? session.map(CueMatter.ID.session)
                ?? memory.map(CueMatter.ID.memory) ?? .named(title)
            return CueMatter(id: id, title: title, said: said, at: message.createdAt, project: home?.project, target: target,
                left: left ? CueMatter.Left(session: session, until: max(message.createdAt, message.modifiedAt)) : nil)
        }
        // 又留给他、又让它等别的会话的：写要他定什么的那句，留给他的排最后
        let items = message.tools?.items ?? [], done = (items.filter { $0.kind != .leave } + items.filter { $0.kind == .leave }).compactMap { item -> CueMatter? in
            guard !item.failed, let name = item.name, let said = item.note ?? words(item, homes: homes) else { return nil }
            return matter(
                name, said, task: item.task, session: item.session, memory: item.memory, left: item.kind == .leave,
                target: CueTarget(task: item.task, session: item.session, memory: item.memory))
        }
        return switch message.wake {
        case .sessionActivity(let stirs):
            // 出了事而 Cue 没写一句的：照实写出了什么事
            stirs.compactMap { stir -> CueMatter? in
                guard let trouble = stir.kind.trouble else { return nil }
                let left = stir.kind != .stalled
                if let session = stir.session {
                    let id = SessionState.recordID(sessionID: session)
                    return matter(message.name(session: session), trouble, session: id, left: left, target: .session(id, sessionID: session))
                }
                return stir.task.map { matter(message.name(task: $0), trouble, task: $0, left: left, target: .task($0)) }
            } + done
        case .schedule(let fires):
            fires.compactMap { fire -> CueMatter? in
                let last = CueScheduled.Last(due: fire.due, at: message.createdAt)
                guard last.late, let line = lines[fire.line] else { return nil }
                return matter(SessionProgress.gist(line.text), ScheduleText.missed(last), target: line.task.map(CueTarget.task) ?? .schedules)
            } + done
        case .enabled, .message, .idle, nil: done
        }
    }

    /// 不带那一句的（建任务、开工这些，CuePad 替 Cue 留给他的）：只写做了什么。对会话说话、改任务、看一眼的不写。
    private static func words(_ item: ChatMessage.Tools.Item, homes: [UUID: TaskHome]) -> String? {
        switch item.kind {
        case _ where item.memory != nil: CueActivity.Touch.remembered
        case .leave: String(localized: "有新回复")
        case .done: item.task.map { task in homes[task].map { $0.task == task } ?? true ? String(localized: "已完成") : String(localized: "做完一步") }
        case .add, .start, .stop, .schedule: item.kind.verb
        case .talk, .edit, .read, .command, .search, .other, .said, .ask: nil
        }
    }
}

extension [TaskBoard.Held] {
    /// 还在等他的那几件：此刻等他的那一停，就是这一句说的那一停。他回过、之后又停下的是另一停。
    func waiting(_ matters: [CueMatter]) -> Set<CueMatter.ID> {
        let ready = Dictionary(filter { !$0.later }.map { (CueMatter.ID.task($0.item.id), $0.asks) }) { first, _ in first }
        return Set(matters.compactMap { matter in
            guard let left = matter.left, let asks = ready[matter.id], asks.contains(where: { left.covers($0.session) }) else { return nil }
            return matter.id
        })
    }
}

private nonisolated extension CueChange.Kind {
    var trouble: String? {
        switch self {
        case .failed: String(localized: "出错")
        case .undelivered: String(localized: "消息未送达")
        case .stalled: String(localized: "子代理无响应")
        case .settled, .waitingForUser, .done, .asked, .told: nil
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
