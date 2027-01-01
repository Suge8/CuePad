import CueStore
import Foundation

nonisolated struct ChatEntry: Identifiable, Equatable, Sendable {
    enum Role: Equatable, Sendable {
        case user, answer, pi, notice(ChatNotice), machine
        case outgoing(DeliveryRequest)
        /// 照他点的名叫来的一位（`cuepad call`），排在点名的那句话下面
        case call(HelperCall)
        /// 在这条对话里做完的别的一件事（`Chat.marking`）
        case finished(FinishedTask)
        /// 说的话摆在外面的一轮（`Chat.laid`）：头上那一行；说的一段，带着说完做的几步
        case process(ChatMessage.Tools), beat(Chat.Beat)

        var isOutgoing: Bool { if case .outgoing = self { true } else { false } }

        var speaker: RoundEnds.Speaker? {
            switch self {
            case .user, .answer, .outgoing: .you
            case .pi: .reply
            case .notice, .machine, .call, .finished, .process, .beat: nil
            }
        }
    }

    /// 你说的一句按请求的编号认，落库后也是：从在途到落下，对话里始终是同一条，点开着的不合上，滚动区也认得出它还在原处
    let id: UUID
    let role: Role
    let text: String
    var at: Date?
    /// 回复：从你上一句话到它，过了多久
    var took: TimeInterval?
    var tools: ChatMessage.StoredTools?
    /// 回复：这一轮里排在它前面、收进它的过程的，早的在前（`Chat.folded`）
    var past: [ChatEntry] = []
    /// 说的话摆在外面的是哪一轮（`Chat.laid`），点开没点开按它记（`ChatFolds`）。回复没有的：过程收在它自己那一行里
    var round: UUID?
    /// 过程的各条：那一轮落成的回答；在跑的没有
    var reply: UUID?
    /// 接着同一轮的上一条，挨得近
    var joined = false
    /// 那一轮最新说的，与前面说过的隔开一档
    var parted = false
    var question: String?
    var fromCue = false
    /// 叫它来帮忙的那条会话说的（`cuepad call`）：气泡上标出是哪一条，点过去。
    var caller: ChatCaller?

    /// 就是这一条，或收在它的过程里
    func holds(_ id: UUID) -> Bool { self.id == id || past.contains { $0.id == id } }

    /// 你自己说的：Cue 代发的、叫它来的会话说的不算
    var isMine: Bool { role.speaker == .you && !fromCue && caller == nil }

    /// 到的时候等上面让开、再在终位淡入（`AnyTransition.arrival`）：别处发来的一句、你答的、叫来的那一位、子代理交回的、做完了一件、一轮被停下的那行字。
    var arrivesLate: Bool {
        switch role {
        case .user, .answer, .call, .machine, .finished: true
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
            id: request.id, role: .outgoing(request), text: request.said, fromCue: request.isFromCue,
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
        case .beat, nil: return nil
        }
    }
}

private nonisolated enum Timed {
    case answer(ChatMessage)
    case stranded(DeliveryRequest)

    var at: Date {
        switch self {
        case .answer(let message): message.at
        case .stranded(let request): request.createdAt
        }
    }
}

nonisolated enum Chat {
    /// `origins`：你的话里不是他说的那几句是谁说的（`CueStore.deliveryOrigins`）；`callers`：叫它来的会话叫什么。
    static func entries(
        _ messages: [ChatMessage], outgoing: [DeliveryRequest], origins: [UUID: DeliveryOrigin],
        callers: [String: String], calls: [HelperCall] = [], at moment: Speech.Moment
    ) -> [ChatEntry] {
        let tail = outgoing.firstIndex { !Speech.trip($0, at: moment).stranded } ?? outgoing.endIndex
        let answers = messages.filter { $0.role == .known(.answer) }.map { (at: $0.at, key: $0.id.uuidString, item: Timed.answer($0)) }
        let stranded = outgoing[..<tail].map { (at: $0.createdAt, key: $0.id.uuidString, item: Timed.stranded($0)) }
        var waiting = (answers + stranded).sorted { ($0.at, $0.key) < ($1.at, $1.key) }.map(\.item)[...]
        let helpers = Dictionary(grouping: calls, by: \.ticket)
        var entries: [ChatEntry] = [], asked: Date?
        func place(before time: Date?) {
            while let next = waiting.first, time.map({ next.at < $0 }) ?? true {
                switch next {
                case .answer(let message):
                    entries.append(ChatEntry(id: message.id, role: .answer, text: message.shown, question: message.question))
                case .stranded(let request):
                    entries.append(.outgoing(request, callers: callers))
                }
                waiting.removeFirst()
            }
        }
        for message in messages where message.role != .known(.answer) {
            guard let role = ChatEntry.Role(message) else { continue }
            place(before: message.at)
            if role == .user { asked = message.at }
            let origin = message.origin(origins)
            entries.append(ChatEntry(
                id: message.deliveryID ?? message.id, role: role, text: message.text, at: message.at,
                took: role == .pi ? asked.map(message.at.timeIntervalSince) : nil,
                tools: message.storedTools, fromCue: origin == .cue, caller: ChatCaller(origin, names: callers)))
            if let ticket = message.deliveryID { entries += (helpers[ticket] ?? []).map { ChatEntry(id: $0.id, role: .call($0), text: $0.asked) } }
        }
        place(before: nil)
        entries += outgoing[tail...].map { .outgoing($0, callers: callers) }
        return entries
    }

    /// 在这条对话里做完的几件各排在哪：记着哪一条说到它做成了的，接在那一条后面；没记下的接在做完时的那一轮后面，你下一句话之前。`finished` 先做完的在前。
    static func marking(_ finished: [FinishedTask], in items: [ChatEntry]) -> [ChatEntry] {
        finished.reduce(into: items) { items, task in
            let told = task.passage.flatMap { passage in items.firstIndex { $0.holds(passage) } }.map { $0 + 1 }
            var place = told ?? items.firstIndex { entry in entry.role.speaker == .you && entry.at.map { $0 > task.at } == true } ?? items.endIndex
            while items.indices.contains(place), case .finished = items[place].role { place += 1 }
            items.insert(ChatEntry(id: task.id, role: .finished(task), text: task.name, at: task.at), at: place)
        }
    }

    /// 过程的一拍：说一段，接着做几步。开头没说就做的那几步没有话；说完没做事的 `steps` 是空的。各样的编号是它在整轮里排第几。
    struct Beat: Equatable, Identifiable, Sendable {
        let items: ArraySlice<ChatMessage.Tools.Item>
        /// 在跑的这一轮最新说的
        var newest = false

        var id: Int { items.startIndex }
        var said: ChatMessage.Tools.Item? { items.first.flatMap { $0.kind == .said ? $0 : nil } }
        var steps: ArraySlice<ChatMessage.Tools.Item> { said == nil ? items : items.dropFirst() }
    }

    static func beats(_ items: [ChatMessage.Tools.Item]) -> [Beat] {
        let starts = items.indices.filter { $0 == 0 || items[$0].kind == .said }
        return zip(starts, starts.dropFirst() + [items.count]).map { Beat(items: items[$0..<$1]) }
    }

    /// 说的话摆在外面的一轮（在跑的，他看着做完的：`ChatDerived`）排成几条：头上那一行，接着说一段一条；落成了的，最后是回答（`reply`）。
    /// 各是对话里的一条，再长也只排眼前那几段（`ChatSegments`），走一步只有最后一条变。
    static func laid(_ tools: ChatMessage.Tools?, round: UUID, reply: ChatEntry? = nil) -> [ChatEntry] {
        let said = beats(tools?.items ?? []).filter { $0.said != nil }, past = reply?.past ?? []
        var rows: [ChatEntry] = []
        if tools.map({ $0.steps > 0 || $0.cache?.recached != nil }) == true || !past.isEmpty {
            rows.append(ChatEntry(id: round, role: .process(tools ?? ChatMessage.Tools()), text: "", took: reply?.took, past: past))
        }
        for (index, beat) in said.enumerated() {
            var beat = beat
            beat.newest = reply == nil && index == said.count - 1
            // 说的话都有编号（`Tools.say`），就是它落成回答时的那个：最后那段落成回答，还是这一条
            rows.append(ChatEntry(
                id: beat.said?.record ?? ChatMessage.recordID(sessionID: round.uuidString, entryID: "\(beat.id)"), role: .beat(beat), text: beat.said?.target ?? "", at: beat.said?.at))
        }
        if var reply {
            (reply.tools, reply.past) = (nil, [])
            rows.append(reply)
        }
        for index in rows.indices { (rows[index].round, rows[index].reply, rows[index].joined) = (round, reply?.id, index > 0) }
        if let last = rows.indices.last { rows[last].parted = said.count > (reply == nil ? 1 : 0) }
        return rows
    }

    struct Count: Equatable {
        let kind: ChatMessage.Tools.Kind
        let count: Int
        let spoken: String
    }

    static func counts(_ steps: some Collection<ChatMessage.Tools.Item>, cue: String) -> [Count] {
        func count(_ kind: ChatMessage.Tools.Kind) -> Int { steps.count { $0.kind == kind } }
        let edits = count(.edit), commands = count(.command), reads = count(.read), searches = count(.search), others = count(.other), talks = count(.talk)
        return [
            Count(kind: .edit, count: edits, spoken: String(localized: "改了 \(edits) 个文件")),
            .init(kind: .command, count: commands, spoken: String(localized: "运行了 \(commands) 条命令")),
            .init(kind: .read, count: reads, spoken: String(localized: "读了 \(reads) 个文件")),
            .init(kind: .search, count: searches, spoken: String(localized: "搜索了 \(searches) 次")),
            .init(kind: .other, count: others, spoken: String(localized: "\(others) 次工具调用")),
            .init(kind: .talk, count: talks, spoken: String(localized: "对 \(cue) 说了 \(talks) 句")),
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

    /// 各样的身份：前后两份过程有一样相同，就是同一轮
    static func keys(_ tools: ChatMessage.Tools?) -> Set<String> { Set(tools?.items.compactMap { $0.record?.uuidString ?? $0.calls?.first } ?? []) }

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
            case .answer, .beat, nil: break
            }
        }
        return nil
    }

    static func diffLabel(added: Int?, removed: Int?) -> String {
        [added.flatMap { $0 > 0 ? "+\($0)" : nil }, removed.flatMap { $0 > 0 ? "−\($0)" : nil }].compactMap { $0 }.joined(separator: " ")
    }

    /// 作答、斜杠命令、设置这些不是你说的话，不算：命令在会话文件里没有带请求 id 的用户消息，挂了永远换不掉。
    static func outgoing(_ deliveries: [DeliveryRequest], messages: [ChatMessage]) -> [DeliveryRequest] {
        let arrived = Set(messages.compactMap(\.deliveryID))
        return deliveries.filter { $0.mode.known?.landsAsMessage == true && !arrived.contains($0.id) }
    }

    static func lastSaid(_ messages: [ChatMessage]) -> String? {
        messages.last { $0.role == .known(.user) }.map { SkillCall.shown($0.text) }?.nonEmpty
    }

    static func undeliveredNote(_ count: Int) -> String? { count > 0 ? String(localized: "\(count) 条未送达") : nil }

    static let transcriptWindow: TimeInterval = 7 * 86_400

    static func needsTranscript(_ session: SessionState, messages: [ChatMessage]) -> Bool {
        messages.isEmpty && Date.now.timeIntervalSince(session.stateSince) > transcriptWindow
    }
}
