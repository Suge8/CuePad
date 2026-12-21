#if os(macOS)
import CueAgent
import CueBridge
import CueStore
import CueText
import Foundation

extension CueKeeper {
    func wakeUp(
        _ wake: CueWake, said: String? = nil, related: [String] = [], images: [MessageImage] = [], delivering: [UUID] = []
    ) async throws -> Bool {
        guard let shift else { return false }
        let store = self.store, now = self.now
        let mark = try await store.lastWrite()
        let changes = try await self.changes(at: now)
        let failure = setbacks.first { $0.wake == wake }?.failure ?? retrying
        let envelope = CueEnvelope.render(try await CueEnvelope.read(
            from: store, wake: wake, changes: changes, now: setup.timing.clock(), host: setup.recorder.hostID,
            language: CueInterface.current.writing(after: said), retrying: failure.map(Self.firstLine), related: related))
        var parts = [envelope]
        if !shift.primed || renewDue(shift, now: now) {
            if shift.primed {
                do {
                    try await shift.brain.newSession()
                } catch {
                    await broke(ShownText("开不了新会话：\(ShownText(error).embedded)"))
                    return false
                }
                Self.log.notice("Cue 换新：开了新会话")
                updateShift {
                    $0.context = nil
                    $0.lastRequest = nil
                }
            }
            let views = [CueMemoryView(try await store.cueMemory()).viewText, CueView.render(try await store.cueMessages(limit: CueView.fetched))]
            parts.insert(contentsOf: views.compactMap { $0 }, at: 0)
        }
        if let said { parts.append(said) }
        let sent = parts.joined(separator: "\n"), sending = UUID()
        guard try await hand(sent, images: images, id: sending, delivering: delivering) else { return false }
        var turn = Turn(
            answersYou: wake == .message || !shift.taken.isEmpty, round: beginRound(wake, sent: [sent], at: now),
            selfStarted: wake == .message ? nil : wake, delivered: shift.taken, mark: mark, stops: Self.stops(in: wake, changes))
        Self.log.notice("Cue 醒来：\(String(describing: wake).prefix(60), privacy: .public)，回复写成 \(turn.author.rawValue, privacy: .public)")
        if !turn.answersYou {
            do {
                turn.round.row = try await store.recordCueRound(nil, startedAt: now, answersYou: false, tools: nil, wake: wake)
            } catch {
                Self.log.error("Cue 这一轮的经过没能写进资料库：\(error.localizedDescription, privacy: .public)")
            }
        }
        updateShift {
            $0.primed = true
            $0.turn = turn
            $0.taken = []
        }
        retrying = nil
        heardAt = setup.timing.awake()
        return true
    }

    func hand(_ text: String, images: [MessageImage], id sending: UUID, delivering ids: [UUID]) async throws -> Bool {
        guard let shift else { return false }
        if !ids.isEmpty {
            updateShift { $0.handed[sending] = ids }
            do {
                try await store.markCueMessagesDelivered(ids)
            } catch {
                updateShift { $0.handed[sending] = nil }
                throw error
            }
            unfetchable.subtract(ids)
        }
        do {
            try await shift.brain.send(text, images: images, id: sending)
            return true
        } catch {
            await broke(ShownText("发不进去：\(ShownText(error).embedded)"))
            return false
        }
    }

    private static func stops(in wake: CueWake, _ due: [CueChange]) -> [CueLeft] {
        guard case .sessionActivity = wake else { return [] }
        return due.filter { [.settled, .waitingForUser, .failed].contains($0.kind) }
            .compactMap { $0.session.map { CueLeft(sessionID: $0.sessionID, since: $0.stateSince) } }
    }

    /// 这次醒来要先开新会话（换新，唯一规则；只在一次醒来开始时判断，不在一轮中途换）：上下文到了换新线，或距上一次模型请求超过提示缓存的时长（缓存已过期，接着用要把整段原价重写；
    /// 换新只写固定前缀与视图，从不更贵）。还没请求过模型的会话不换。不多跑一轮、不先写交接：实测缓存热时先写交接再换没有带来提升，交接还每次写超 600 字。
    func renewDue(_ shift: Shift, now: Date) -> Bool {
        guard let used = shift.context?.used, let last = shift.lastRequest else { return false }
        return used >= setup.timing.renewAt || now.timeIntervalSince(last) > setup.timing.cacheLifetime.seconds
    }

    func ready(_ pending: [CueMessage]) -> [CueMessage] {
        pending.filter { message in
            guard !unfetchable.contains(message.id) else { return true }
            let missing = CueFormat.attachmentKeys(in: message.text).filter { store.files.fileURL(for: $0) == nil }
            guard !missing.isEmpty else { return true }
            if fetchingFiles[message.id] == nil {
                fetchingFiles[message.id] = fetch(missing, for: message.id, until: store.timing.now().addingTimeInterval(DeliveryRequest.phaseLimit))
            }
            return false
        }
    }

    private func fetch(_ keys: [String], for message: UUID, until deadline: Date) -> Task<Void, Never> {
        let fetchFile = setup.fetchFile, timing = store.timing, files = store.files
        return Task {
            let failure: ShownText?
            do {
                switch try await fetchAttachments(Set(keys), into: files, until: { try await timing.sleepUntil(deadline) }, using: { _ = try await fetchFile($0) }) {
                case .arrived: failure = nil
                case .expired: failure = ShownText("附件到期还没传到这台 Mac")
                case .missing: failure = ShownText("附件取过了仍不在这台 Mac 上")
                }
            } catch is CancellationError {
                return
            } catch {
                failure = ShownText(error)
            }
            if let failure {
                unfetchable.insert(message)
                await say(.cue, ShownText("你发的附件没能交给我：\(failure.embedded)"))
            }
            fetchingFiles[message] = nil
            input.yield(.kick)
        }
    }

    func images(in pending: [CueMessage], for brain: any HostedSession) async -> [MessageImage] {
        guard brain.seesImages else { return [] }
        let contents = pending.filter { $0.author == .known(.you) && CueFormat.hasAttachments($0.text) }.map { SendContent(stored: $0.text) }
        guard !contents.isEmpty else { return [] }
        do {
            return try contents.flatMap { try $0.messageImages(from: store.files) }
        } catch {
            await say(.cue, ShownText("你发的图没能交给我：\(ShownText(error).embedded)"))
            return []
        }
    }

    func reply(_ text: ShownText, in turn: Turn) async {
        do {
            try await store.replyCueRound(startedAt: turn.round.startedAt, reply: text, as: turn.author, answersYou: turn.answersYou, answeredRequests: turn.delivered)
        } catch {
            Self.log.error("Cue 这一轮的话没能写进资料库：\(error.localizedDescription, privacy: .public)")
        }
    }

    func say(_ author: CueAuthor, _ text: ShownText, urgent: Bool = false) async {
        do {
            try await store.addCueMessage(author, shown: text, urgent: urgent)
        } catch {
            Self.log.error("Cue 的消息没能写进资料库：\(error.localizedDescription, privacy: .public)")
        }
    }

    func schedule(_ date: Date?) {
        guard let date else { return }
        let input = input, timing = store.timing, wake = max(date, now).addingTimeInterval(0.05)
        timer = Task {
            guard (try? await timing.sleepUntil(wake)) != nil else { return }
            input.yield(.kick)
        }
    }

    func save() {
        do {
            try FileManager.default.createDirectory(at: setup.directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(progress).write(to: setup.directory.appending(path: "keeper.json"), options: .atomic)
        } catch {
            Self.log.error("Cue 的对账进度没能存下：\(error.localizedDescription, privacy: .public)")
        }
    }

    func giveBack(_ ids: [UUID]) async {
        owed.formUnion(ids)
        guard !owed.isEmpty else { return }
        do {
            try await store.unmarkCueMessagesDelivered(Array(owed))
            owed = []
        } catch {
            Self.log.error("Cue 没答上的消息没能退回，过一阵再试：\(error.localizedDescription, privacy: .public)")
        }
    }

    /// 额度、登录这类：马上再试也不会好，要等它解开（Cue 卡住、慢速重来）
    static func blocking(_ summary: ErrorSummary) -> Bool { !summary.failure.retries }

    static func firstLine(_ raw: String) -> String {
        String((raw.split(whereSeparator: \.isNewline).first ?? "").prefix(200))
    }

    static func day(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return "\(parts.year!)-\(parts.month!)-\(parts.day!)"
    }
}
#endif
