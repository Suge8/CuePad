#if os(macOS)
import CueBridge
import CueStore
import Foundation

extension VoiceService {
    func startLocal(source: VoiceSound.Source) throws {
        guard call?.isLive != true, remote == nil else { return }
        let session = UUID(), system = try usesSystemVoice()
        let call = newCall(session: session, readAhead: system) { record in
            if system { return SystemLine(source: source) }
            return codexLine(session: session, record: record) { $0.media(source) }
        }
        projectionReaders.removeAll()
        call.start()
        observeCall(call)
    }

    private func newCall(session: UUID, host: String? = nil, readAhead: Bool, line: (VoiceRecord) -> any VoiceLine) -> VoiceCall {
        preview.stop()
        let services = services
        let record = VoiceRecord(store: services.store) { [weak services] text, command in
            guard let services else { throw CancellationError() }
            return try await services.recordVoiceSpeech(text, command: command, host: host, readAhead: readAhead)
        }
        let value = VoiceCall(line(record), record: record, session: session)
        call = value
        return value
    }

    private func codexLine(session: UUID, record: VoiceRecord, media: (CodexLine.Dependencies) -> any VoiceMedia) -> CodexLine {
        let services = services
        var dependencies = CodexLine.Dependencies(access: { [weak services] in
            guard let services else { throw CancellationError() }
            return try await Self.codexAccess(services)
        })
        codex(&dependencies, record)
        return CodexLine(dependencies, session: session, media: media(dependencies)) { [store = services.store] in try await store.cueProfile() ?? CueProfile() }
    }

    private static func codexAccess(_ services: AppServices) async throws -> CodexAccess {
        if let access = try DebugHooks.voiceAccess() { return access }
        let codex = if let debug = DebugHooks.voiceCodex { debug } else { await services.agents.executable(.codex) }
        do { return try await services.agents.integration.codexAccess(executable: codex) } catch {
            // 记着能用、其实拿不到凭证：重查一遍，下一通就知道
            if !Task.isCancelled { recheck(services.macAgents) }
            throw error
        }
    }

    private static func recheck(_ agents: MacAgentsRecorder) {
        Task {
            do { try await agents.record(redetecting: true) }
            catch { AppServices.log.error("Agents not rechecked after a failed call: \(String(describing: error), privacy: .public)") }
        }
    }

    /// Cue 正在写的回答一句句交给这通念，直到挂断。`latest` 说完也留着，所以这一轮开始前写的不算。
    private func readAhead(_ call: VoiceCall) {
        guard call.line.readsAhead else { return }
        Task { [weak self, weak call] in
            for await writing in Observations.untilFinished({ [weak self, weak call] () -> Observations<Writing?, Never>.Iteration in
                guard let self, call?.isLive == true else { return .finish }
                return .next(services.cue.keeper.flatMap(Writing.init))
            }) {
                if let call, let writing { call.writing(writing.text, round: writing.round, done: writing.done, answering: writing.requests) }
            }
        }
    }

    private struct Writing: Equatable {
        let text: String
        let round: Date
        let done: Bool
        let requests: [UUID]

        init?(_ keeper: CueKeeper) {
            guard let turn = keeper.turn, let latest = keeper.speech.latest, latest.mark.since >= turn.round.startedAt else { return nil }
            text = latest.text
            round = turn.round.startedAt
            done = keeper.speech.draft == nil
            requests = turn.delivered
        }
    }

    func receiveSignal(_ received: VoiceReceivedSignal) async {
        if case .command(let command) = received.payload {
            receiveCommand(command, header: received.header)
            return
        }
        if case .media(.offer(let offer)) = received.payload {
            await acceptOffer(offer, header: received.header)
            return
        }
        let header = received.header
        if case .media(.resume(let ask)) = received.payload {
            if ask { answer(header) }
            return
        }
        guard let remote, remote.leg.session == header.session, remote.leg.link == .bound(local: header.recipient, peer: header.sender) else { return }
        switch received.payload {
        case .media(.speech(let number, let speech)): if remote.leg.hears(number) { remote.onSpeech(speech) }
        case .media(.event(.connected)):
            remote.leg.connected = true
            remote.onEvent(.connected)
        case .media(.event(.ended(let reason))), .media(.hangup(let reason)): remote.departed(reason)
        default: remote.departed(.protocolRejected)
        }
    }

    func rebind(_ header: VoiceSignalHeader) {
        guard let call, VoiceSessionID(call.session) == header.session else { return }
        let device = header.sender.device
        var changed = false
        if let remote, remote.leg.session == header.session {
            guard remote.leg.link?.peerDevice == device else { return }
            if remote.leg.rebind(header, signaling: signaling) {
                changed = true
                call.mark("relinked by \(header.purpose)")
                for (id, outcome) in remote.results {
                    Task { await sendResult(.init(command: id, outcome: outcome), session: header.session, to: header.sender) }
                }
            }
        }
        if let reader = projectionReaders[device], reader.sender == header.sender, reader.recipient == header.recipient {} else {
            projectionReaders[device] = header
            changed = true
        }
        guard changed, projection?.session == header.session else { return }
        pushProjection(to: device)
    }

    func waitsForRelink(_ session: VoiceSessionID) -> Bool { false }

    func hangUp() async { call?.hangUp() }

    func setMuted(_ value: Bool) async throws {
        guard canMute, let call else { throw VoiceIssue.busy }
        call.setMuted(value)
    }

    private func answer(_ header: VoiceSignalHeader) {
        guard let call, VoiceSessionID(call.session) == header.session, let signaling else { return }
        Task {
            let scope = VoiceOperationScope()
            defer { scope.end() }
            do {
                try await scope.perform(within: VoiceTiming.send) {
                    try await signaling.sendVoice(.media(signal: .resume(ask: false)), session: header.session, to: header.sender)
                }
            } catch { AppServices.log.error("Voice resume answer not sent: \(String(describing: error))") }
        }
    }

    private func acceptOffer(_ offer: VoiceOffer, header: VoiceSignalHeader) async {
        guard let signaling else { return }
        let speech = offer.version == VoiceSignalFormat.speechVersion
        guard speech || offer.version == VoiceSignalFormat.callVersion else {
            AppServices.log.notice("Voice offer from signal version \(offer.version), this Mac speaks \(VoiceSignalFormat.callVersion)")
            return await rejectOffer(header, issue: .relayUnsupported)
        }
        // 上一通挂了、还在等最后一句交过来：等它收完，不回"正忙"
        if call?.phase == .closing { for await live in Observations({ [weak self] in self?.call?.isLive == true }) where !live { break } }
        guard call?.isLive != true, remote == nil else {
            await rejectOffer(header, issue: .busy)
            return
        }
        let media = VoiceRemoteMedia(header: header, offer: offer, signaling: signaling)
        remote = media
        do {
            let profile = try await services.store.cueProfile()
            guard remote === media else { return }
            guard media.available else { return release(media) }
            guard profile?.activeHost == services.hostID else {
                release(media)
                await rejectOffer(header, issue: .cueUnavailable)
                return
            }
            let call = newCall(session: header.session.rawValue, host: services.hostID, readAhead: speech) { record in
                if speech { return RemoteSystemLine(phone: media) }
                return codexLine(session: header.session.rawValue, record: record) { _ in media }
            }
            projectionReaders = [header.sender.device: header]
            call.ended = { [weak self, weak media] in if let media { self?.release(media) } }
            call.start()
            observeCall(call)
        } catch {
            release(media)
            await rejectOffer(header, issue: .storageUnavailable)
        }
    }

    private func release(_ media: VoiceRemoteMedia) {
        if remote === media { remote = nil }
    }

    private func rejectOffer(_ header: VoiceSignalHeader, issue: VoiceIssue) async {
        do {
            let value = VoiceCallProjection(session: header.session, phase: .failed(issue), requests: [], replies: [])
            try await signaling?.sendVoice(.projection(value: value), session: header.session, to: header.sender)
        } catch { AppServices.log.error("Voice offer rejection not sent: \(String(describing: error), privacy: .public)") }
    }

    private func observeCall(_ call: VoiceCall) {
        readAhead(call)
        observing?.cancel()
        observing = Task { [weak self] in
            for await result in Observations({ [weak self] in self.map { service in Result { try service.fullProjection(call) } } }) {
                guard let self, let result, !Task.isCancelled else { return }
                let value: VoiceCallProjection
                switch result {
                case .success(let projection): value = projection
                case .failure:
                    call.inputs.continuation.yield(.failed(.other("Voice projection storage unavailable")))
                    continue
                }
                guard self.call === call else { return }
                self.show(value)
                for (device, reader) in self.projectionReaders where reader.session == value.session { self.pushProjection(to: device) }
            }
        }
    }

    private func sendProjection(_ value: VoiceCallProjection, to reader: VoiceSignalHeader) async -> Bool {
        let sending = VoiceOperationScope()
        defer { sending.end() }
        do {
            try await sending.perform(within: VoiceTiming.send) {
                guard let signaling = self.signaling else { throw VoiceSignalError.unavailable }
                try DebugHooks.voiceProjectionSend()
                try await signaling.sendVoice(.projection(value: value.bounded()), session: reader.session, to: reader.sender)
            }
            return true
        } catch {
            AppServices.log.error("Voice projection not sent: \(String(describing: error))")
            return false
        }
    }

    private func pushProjection(to device: VoiceDeviceID) {
        guard projectionSenders[device] == nil else { return }
        projectionSenders[device] = Task { [weak self] in
            var sent: (VoiceCallProjection, VoiceSignalHeader)?
            while let self, !Task.isCancelled {
                guard let reader = self.projectionReaders[device], let value = self.projection, value.session == reader.session,
                      sent.map({ $0.0 != value || $0.1 != reader }) ?? true else {
                    self.projectionSenders[device] = nil
                    return
                }
                if await self.sendProjection(value, to: reader) { sent = (value, reader) }
                else if (try? await Task.sleep(for: .seconds(1))) == nil { return }
            }
        }
    }

    func connectionClosed(local: VoiceEndpoint?, peer: VoiceEndpoint?, reason: VoiceEndReason) async {
        guard let remote, remote.leg.carries(local: local, peer: peer) else { return }
        await remote.leg.closed(reason, signaling: signaling, canWait: call?.isLive == true)
    }
}
#endif
