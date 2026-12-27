import CueStore
import Foundation

nonisolated struct ChatEntry: Identifiable, Equatable, Sendable {
    enum Role: Equatable, Sendable {
        case user, answer, pi, notice(ChatNotice), machine, preview
        case outgoing(DeliveryRequest)
        /// 这一轮里先前的回复与子代理交回收成的一条（`Chat.traced`）
        case trace([ChatEntry])
        /// 照他点的名叫来的一位（`cuepad call`），排在点名的那句话下面
        case call(HelperCall)

        var isOutgoing: Bool { if case .outgoing = self { true } else { false } }

        var speaker: RoundEnds.Speaker? {
            switch self {
            case .user, .answer, .outgoing: .you
            case .pi: .reply
            case .notice, .machine, .preview, .trace, .call: nil
            }
        }
    }

    let id: UUID
    let role: Role
    let text: String
    var at: Date?
    /// 回复：从你上一句话到它，过了多久
    var took: TimeInterval?
    var tools: ChatMessage.StoredTools?
    /// 回复：没有谁叫，接着上一条写的（`ChatMessage.unprompted`）
    var unprompted = false
    /// 回复：同一份回答先前写过的几稿，早的在前（`Chat.versioned`）
    var versions: [ChatEntry] = []
    var previews: [PreviewItem] = []
    var question: String?
    var fromCue = false
    /// 叫它来帮忙的那条会话说的（`cuepad call`）：气泡上标出是哪一条，点过去。
    var caller: ChatCaller?
    /// 你说的这句在途时已经作为请求（`outgoing`）摆在对话里：落库后换成的这一条接在同一处，不再淡入一遍；还在飞的话按请求的编号接着认领（`SendFlight`）。
    var replaces: UUID?

    /// 你自己说的：Cue 代发的、叫它来的会话说的不算
    var isMine: Bool { role.speaker == .you && !fromCue && caller == nil }

    /// 到的时候等上面让开、再在终位淡入（`AnyTransition.arrival`）：别处发来的一句、一轮被停下的那行字。
    var arrivesLate: Bool {
        switch role {
        case .user: replaces == nil
        case .notice(let notice): !notice.changesContext
        default: false
        }
    }
}

nonisolated struct ChatCaller: Equatable, Sendable {
    let session: String
    let name: String

    init?(_ origin: DeliveryOrigin?, names: [String: String]) {
        guard let session = origin?.caller else { return nil }
        self.session = session
        name = names[session] ?? String(session.prefix(8))
    }
}

private nonisolated extension ChatEntry {
    static func outgoing(_ request: DeliveryRequest, callers: [String: String]) -> ChatEntry {
        ChatEntry(
            id: request.id, role: .outgoing(request), text: request.content, fromCue: request.isFromCue,
            caller: ChatCaller(request.origin?.known, names: callers))
    }
}

private nonisolated extension ChatEntry.Role {
    init?(_ message: ChatMessage) {
        switch message.role.known {
        case .user: self = .user
        case .pi: self = .pi
        case .machine: self = .machine
        case .answer: self = .answer
        case .system: guard let notice = message.notice else { return nil }; self = .notice(notice)
        case nil: return nil
        }
    }
}

private nonisolated enum Timed {
    case answer(ChatMessage)
    case preview(PreviewItem)
    case stranded(DeliveryRequest)

    var at: Date {
        switch self {
        case .answer(let message): message.at
        case .preview(let preview): preview.createdAt
        case .stranded(let request): request.createdAt
        }
    }
}

nonisolated enum Chat {
    /// `origins`：你的话里不是他说的那几句是谁说的（`CueStore.deliveryOrigins`）；`callers`：叫它来的会话叫什么。
    static func entries(
        _ messages: [ChatMessage], previews: [PreviewItem], deliveries: [DeliveryRequest], outgoing: [DeliveryRequest], origins: [UUID: DeliveryOrigin],
        callers: [String: String], calls: [HelperCall] = [], at moment: Speech.Moment
    ) -> [ChatEntry] {
        let tail = outgoing.firstIndex { Speech.trip($0, at: moment).failure == nil } ?? outgoing.endIndex
        let answers = messages.filter { $0.role == .known(.answer) }.map { (at: $0.at, key: $0.id.uuidString, item: Timed.answer($0)) }
        let batches = previews.map { (at: $0.createdAt, key: $0.id.uuidString, item: Timed.preview($0)) }
        let stranded = outgoing[..<tail].map { (at: $0.createdAt, key: $0.id.uuidString, item: Timed.stranded($0)) }
        var waiting = (answers + batches + stranded).sorted { ($0.at, $0.key) < ($1.at, $1.key) }.map(\.item)[...]
        let requested = Set(deliveries.map(\.id))
        let helpers = Dictionary(grouping: calls, by: \.ticket)
        var entries: [ChatEntry] = [], asked: Date?
        func place(before time: Date?) {
            while let next = waiting.first, time.map({ next.at < $0 }) ?? true {
                switch next {
                case .answer(let message):
                    entries.append(ChatEntry(id: message.id, role: .answer, text: message.shown, question: message.question))
                    waiting.removeFirst()
                case .preview(let first):
                    let batch = waiting.prefix { if case .preview(let preview) = $0 { preview.createdAt == first.createdAt } else { false } }
                        .compactMap { if case .preview(let preview) = $0 { preview } else { nil } }
                    entries.append(ChatEntry(id: first.id, role: .preview, text: first.title, previews: batch))
                    waiting.removeFirst(batch.count)
                case .stranded(let request):
                    entries.append(.outgoing(request, callers: callers))
                    waiting.removeFirst()
                }
            }
        }
        for message in messages where message.role != .known(.answer) {
            guard let role = ChatEntry.Role(message) else { continue }
            place(before: message.at)
            if role == .user { asked = message.at }
            let origin = message.origin(origins)
            entries.append(ChatEntry(
                id: message.id, role: role, text: message.text, at: message.at, took: role == .pi ? asked.map(message.at.timeIntervalSince) : nil,
                tools: message.storedTools, unprompted: message.unprompted, fromCue: origin == .cue, caller: ChatCaller(origin, names: callers),
                replaces: message.deliveryID.flatMap { requested.contains($0) ? $0 : nil }))
            if let ticket = message.deliveryID { entries += (helpers[ticket] ?? []).map { ChatEntry(id: $0.id, role: .call($0), text: $0.asked) } }
        }
        place(before: nil)
        entries += outgoing[tail...].map { .outgoing($0, callers: callers) }
        return entries
    }

    struct Process: Equatable {
        struct Count: Equatable {
            let kind: ChatMessage.Tools.Kind
            let count: Int
            let spoken: String
        }

        var counts: [Count] = []
        var steps: String?
        var recached: String?

        var spoken: Dotted { Dotted(counts.map(\.spoken) + [steps]) }
    }

    static func process(_ stretches: [ChatMessage.Tools]) -> Process? {
        let items = stretches.flatMap(\.items), steps = stretches.map(\.steps).reduce(0, +), missed = stretches.compactMap(\.cache?.recached).reduce(0, +)
        let recached = missed > 0 ? String(localized: "缓存失效，重读 \(CueContext.tokens(missed))") : nil
        guard steps > 0 else { return recached.map { Process(recached: $0) } }
        let edits = items.count { $0.kind == .edit && !$0.failed }
        var counts = [Process.Count(kind: .edit, count: edits, spoken: String(localized: "改了 \(edits) 个文件"))]
        let complete = steps == items.count { $0.kind != .said }
        if complete { counts += looks(items) }
        counts.removeAll { $0.count == 0 }
        return Process(counts: counts, steps: complete && !counts.isEmpty ? nil : String(localized: "共 \(steps) 步"), recached: recached)
    }

    enum ProcessPart: Hashable, Identifiable {
        case steps(Range<Int>)
        case said(Int)

        var id: Int {
            switch self {
            case .steps(let range): range.lowerBound
            case .said(let index): index
            }
        }
    }

    static func parts(_ items: [ChatMessage.Tools.Item]) -> [ProcessPart] {
        var parts: [ProcessPart] = [], start = 0
        for (index, item) in items.enumerated() where item.kind == .said {
            if index > start { parts.append(.steps(start..<index)) }
            parts.append(.said(index))
            start = index + 1
        }
        if items.count > start { parts.append(.steps(start..<items.count)) }
        return parts
    }

    static func looks(_ items: some Collection<ChatMessage.Tools.Item>) -> [Process.Count] {
        func count(_ kind: ChatMessage.Tools.Kind) -> Int { items.count { $0.kind == kind } }
        let commands = count(.command), reads = count(.read), searches = count(.search), others = count(.other)
        return [
            Process.Count(kind: .command, count: commands, spoken: String(localized: "跑了 \(commands) 条命令")),
            .init(kind: .read, count: reads, spoken: String(localized: "读了 \(reads) 个文件")),
            .init(kind: .search, count: searches, spoken: String(localized: "搜了 \(searches) 次")),
            .init(kind: .other, count: others, spoken: String(localized: "\(others) 次工具")),
        ].filter { $0.count > 0 }
    }

    /// 几步一共用了多久：同时跑的那段只算一遍
    static func took(_ steps: some Collection<ChatMessage.Tools.Item>) -> TimeInterval {
        var end = Date.distantPast
        return steps.compactMap { step in step.at.flatMap { at in step.took.map { DateInterval(start: at, duration: max($0, 0)) } } }.sorted().reduce(0) { total, span in
            defer { end = max(end, span.end) }
            return total + max(0, span.end.timeIntervalSince(max(end, span.start)))
        }
    }

    static func keys(_ tools: ChatMessage.Tools?) -> Set<String> {
        Set(tools?.items.compactMap { $0.record?.uuidString ?? $0.calls?.first } ?? [])
    }

    /// 最新那条做完的回答。被停下的那一轮说过的话也落成一条回答，后面跟着"已停止"，不算：在跑时再说一句是打断这一轮、以这句接着做，
    /// 各家这时状态一路是在跑，把那条当成在跑的这一轮的回答，角色就交给它、让开，整段思考都不见了。
    static func answer(in messages: [ChatMessage]) -> ChatMessage? {
        var stopped = false
        for message in messages.reversed() {
            switch message.role.known {
            case .system: if message.notice == .stopped || message.notice == .declined { stopped = true }
            case .user, .machine: stopped = false
            case .pi:
                guard stopped else { return message }
                stopped = false
            case .answer, nil: break
            }
        }
        return nil
    }

    static func landed(_ pending: ChatMessage.Tools, in reply: ChatMessage?) -> Bool {
        guard let reply else { return false }
        return !keys(pending).isDisjoint(with: keys(reply.tools).union([reply.id.uuidString]))
    }

    enum ProcessRow: Hashable {
        case step(Int)
        case looks(Range<Int>)
    }

    static let foldedLooks = 3

    static func rows(_ items: ArraySlice<ChatMessage.Tools.Item>, settled: Bool) -> [ProcessRow] {
        guard settled else { return items.indices.map(ProcessRow.step) }
        var rows: [ProcessRow] = [], start = items.startIndex
        func close(at end: Int) {
            rows += end - start >= foldedLooks ? [.looks(start..<end)] : (start..<end).map(ProcessRow.step)
            start = end + 1
        }
        for index in items.indices where items[index].kind.acts {
            close(at: index)
            rows.append(.step(index))
        }
        close(at: items.endIndex)
        return rows == [.looks(items.indices)] ? items.indices.map(ProcessRow.step) : rows
    }

    static func diffLabel(added: Int?, removed: Int?) -> String {
        [added.flatMap { $0 > 0 ? "+\($0)" : nil }, removed.flatMap { $0 > 0 ? "−\($0)" : nil }].compactMap { $0 }.joined(separator: " ")
    }

    /// 作答、斜杠命令、设置这些不是你说的话，不算：命令在会话文件里没有带请求 id 的用户消息，挂了永远换不掉。
    static func outgoing(_ deliveries: [DeliveryRequest], messages: [ChatMessage]) -> [DeliveryRequest] {
        let arrived = Set(messages.compactMap(\.deliveryID))
        return deliveries.filter { $0.mode == .known(.send) && !arrived.contains($0.id) }
    }

    static func lastSaid(_ messages: [ChatMessage]) -> String? {
        messages.last { $0.role == .known(.user) }.map { SkillCall.shown($0.text) }?.nonEmpty
    }

    static func undeliveredNote(_ count: Int) -> String? { count > 0 ? String(localized: "\(count) 句没送到") : nil }

    static let transcriptWindow: TimeInterval = 7 * 86_400

    static func needsTranscript(_ session: SessionState, messages: [ChatMessage]) -> Bool {
        messages.isEmpty && Date.now.timeIntervalSince(session.stateSince) > transcriptWindow
    }
}
