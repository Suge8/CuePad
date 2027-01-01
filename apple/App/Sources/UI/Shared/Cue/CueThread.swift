import CueStore
import SwiftUI

nonisolated struct CueThread: Equatable, Sendable {
    let messages: [CueMessage]
    let shots: [UUID: [CueShown]]
    let rows: [Row]
    /// 它还没读到的几句：摆成输入框上的水滴（`DropTray`），不在对话里
    let drops: [CueMessage]
    /// 他最后说的那句它读到了、还没答（`CueDigest.LastYou.owed`）
    let owed: Bool
    let joined: Set<UUID>
    /// 下一条紧挨着它（`joined`），底下没有空
    let joinedBelow: Set<UUID>
    let stamps: [UUID: Date]
    let mine: Set<UUID>
    let unread: Set<UUID>
    let rounds: RoundEnds

    var newestNotes: CueNotes? {
        for case .notes(let notes) in rows.reversed() { return notes }
        return nil
    }

    static let limit = 200

    init(
        messages: [CueMessage], owed: Bool, shots: [UUID: [CueShown]],
        unread: Set<UUID>, lines: [UUID: CueMemoryLine], homes: [UUID: TaskHome]
    ) {
        let messages = Self.ordered(messages)
        self.messages = messages
        self.owed = owed
        self.shots = shots
        self.unread = unread
        let drops = messages.filter {
            $0.author == .known(.you) && Speech.trip(delivered: $0.deliveredAt, reachedServer: $0.reachedServer, host: nil, at: .always()).inTransit
        }.suffix(SpokenDrop.most)
        self.drops = Array(drops)
        let waiting = Set(drops.map(\.id)), rows = Self.rows(messages.filter { !waiting.contains($0.id) }, shots: shots, lines: lines, homes: homes)
        self.rows = rows
        let stamps = Self.stamps(rows)
        self.stamps = stamps
        let pairs = zip(rows, rows.dropFirst()).filter { above, row in row.speaker != nil && row.speaker == above.speaker && stamps[row.id] == nil }
        joined = Set(pairs.map(\.1.id))
        joinedBelow = Set(pairs.map(\.0.id))
        rounds = RoundEnds(rows.lazy.map { ($0.id, $0.said) })
        mine = Set(messages.lazy.filter { $0.author == .known(.you) }.map(\.id))
    }

    /// 它答着上一句时他又说的，读到了接在那条回答后面：按说的时刻排的话插到回答上面，回答一下被顶下去，看着还像在答后来这句。
    /// 认回答记着的它答了哪几句，不只凭读到的时刻：没答上再交一次的，读到的时刻会往后挪，那句会从原处搬走。
    private static func ordered(_ messages: [CueMessage]) -> [CueMessage] {
        let answers = messages.filter { $0.answeredRequests?.isEmpty == false }
        func place(_ message: CueMessage) -> (Date, Int) {
            guard message.author == .known(.you), let read = message.deliveredAt,
                let above = answers.last(where: { $0.createdAt > message.createdAt && $0.createdAt < read && $0.answeredRequests?.contains(message.id) == false })
            else { return (message.createdAt, 0) }
            return (above.createdAt, 1)
        }
        return messages.map { (place($0), $0) }.sorted { $0.0 < $1.0 }.map(\.1)
    }

    static func read(from store: isolated CueStore) throws -> CueThread {
        let messages = try store.cueMessages(limit: limit)
        let pointed = messages.filter { !$0.shots.isEmpty }
        let previews = try store.previews(Set(pointed.flatMap { $0.shots.map(\.preview) }))
        var shots: [UUID: [CueShown]] = [:]
        for message in pointed {
            let shown = message.shots.shown(in: previews)
            if !shown.isEmpty { shots[message.id] = shown }
        }
        let fired = messages.flatMap { message -> [UUID] in if case .schedule(let fires)? = message.wake { fires.map(\.line) } else { [] } }
        return CueThread(
            messages: messages, owed: try CueDigest.LastYou.read(from: store)?.owed == true, shots: shots, unread: Set(try store.cueUnread()),
            lines: Dictionary(try store.cueLines(fired).map { ($0.id, $0) }) { first, _ in first },
            homes: try homes(messages, in: store))
    }

    /// 动静写到的几处与 Cue 的话说到的几件，各在哪件整事里。
    private static func homes(_ messages: [CueMessage], in store: isolated CueStore) throws -> [UUID: TaskHome] {
        let notes = messages.filter { $0.author == .known(.note) }, items = notes.flatMap { $0.tools?.items ?? [] }
        let stirs = notes.flatMap { note -> [CueStir] in if case .sessionActivity(let stirs)? = note.wake { stirs } else { [] } }
        return try store.homes(
            tasks: Array(Set(messages.compactMap(\.taskID) + items.compactMap(\.task) + stirs.compactMap(\.task))),
            sessions: Array(Set(items.compactMap(\.session) + stirs.compactMap(\.session).map(SessionState.recordID))))
    }

    enum Row: Identifiable, Equatable, Sendable {
        case you(CueMessage)
        case cue(CueMessage, task: UUID?)
        case result(CueMessage, task: UUID)
        case notes(CueNotes)
        case process(CueMessage, touches: [CueActivity.Touch])

        var id: UUID {
            switch self {
            case .you(let message), .cue(let message, _), .result(let message, _), .process(let message, _): message.id
            case .notes(let notes): notes.id
            }
        }

        var date: Date {
            switch self {
            case .you(let message), .cue(let message, _), .result(let message, _), .process(let message, _): message.createdAt
            case .notes(let notes): notes.date
            }
        }

        var end: Date {
            if case .notes(let notes) = self { notes.end } else { date }
        }

        var taskID: UUID? {
            switch self {
            case .cue(_, let task): task
            case .result(_, let task): task
            case .you, .notes, .process: nil
            }
        }

        var said: RoundEnds.Speaker? {
            switch self {
            case .you: .you
            case .cue, .result: .reply
            case .notes, .process: nil
            }
        }

        var speaker: HorizontalEdge? {
            switch self {
            case .you: .trailing
            case .cue: .leading
            case .result, .notes, .process: nil
            }
        }
    }

    private static func stamps(_ rows: [Row]) -> [UUID: Date] {
        var stamps: [UUID: Date] = [:]
        var previous: Date?
        let calendar = Calendar.current
        for row in rows {
            defer { previous = row.end }
            guard let previous else {
                stamps[row.id] = row.date
                continue
            }
            if row.date.timeIntervalSince(previous) >= ChatTime.gap || !calendar.isDate(row.date, inSameDayAs: previous) { stamps[row.id] = row.date }
        }
        return stamps
    }

    private static func rows(
        _ messages: [CueMessage], shots: [UUID: [CueShown]], lines: [UUID: CueMemoryLine], homes: [UUID: TaskHome]
    ) -> [Row] {
        var shown = Set<UUID>()
        var rows: [Row] = []
        for message in messages {
            switch message.author.known {
            case .you: rows.append(.you(message))
            case .cue:
                if let id = message.taskID, case .notes(let notes) = rows.last {
                    rows.removeLast()
                    if let rest = notes.dropping(homes[id]?.task ?? id) { rows.append(.notes(rest)) }
                }
                if shots[message.id] != nil, let id = message.taskID {
                    shown.insert(id)
                    rows.append(.result(message, task: id))
                    continue
                }
                let task = message.taskID.flatMap { shown.insert($0).inserted ? $0 : nil }
                rows.append(.cue(message, task: task))
            case .note where !message.text.isEmpty: continue
            case .note:
                guard let notes = CueNotes(message, homes: homes, lines: lines) else { continue }
                if case .notes(var open) = rows.last {
                    open.add(notes)
                    rows[rows.count - 1] = .notes(open)
                } else {
                    rows.append(.notes(notes))
                }
            case .round:
                let touches = CueActivity.touches(message.tools)
                if !touches.isEmpty { rows.append(.process(message, touches: touches)) }
            case .session, nil: break
            }
        }
        return rows
    }
}

nonisolated struct CueShown: Identifiable, Equatable, Sendable {
    let preview: PreviewItem
    let look: String
    var id: UUID { preview.id }
}

nonisolated extension [CueShot] {
    /// 那份还在的才摆得出来
    func shown(in previews: [UUID: PreviewItem]) -> [CueShown] { compactMap { shot in previews[shot.preview].map { CueShown(preview: $0, look: shot.look) } } }
}

