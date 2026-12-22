#if os(macOS)
import CueStore
import Foundation
import Observation
import OSLog

@Observable
final class VoiceCall {
    static let log = Logger(subsystem: AppIdentity.id, category: "voice")
    enum Phase: Equatable {
        case connecting, listening, speaking, closing, ended
        case failed(Failure)
    }

    enum Failure: Error, Equatable {
        case issue(VoiceIssue)
        case microphoneDenied, timedOut
        case media(VoiceEndReason)
        case closed(String), server(String), other(String)
    }

    private enum Connection {
        case connecting, ready
        case closing(Phase), finished(Phase)
    }

    private var connection: Connection = .finished(.ended)
    private var outputActive = false
    private(set) var waitingForResponse = false
    private(set) var assistantTurns: Set<String> = []
    private var inputSamples: [Double] = []
    private var outputSamples: [Double] = []
    var samples: [Double] { outputActive ? outputSamples : isMuted ? [] : inputSamples }
    private(set) var userTurn: String?
    let record: VoiceRecord
    private(set) var isMuted = false
    private(set) var audioMs = 0
    @ObservationIgnored var mark: (String) -> Void = { _ in }
    @ObservationIgnored var ended: () -> Void = {}
    @ObservationIgnored let line: any VoiceLine
    @ObservationIgnored let session: UUID
    @ObservationIgnored let inputs = AsyncStream<Input>.makeStream()
    @ObservationIgnored private var muting: Task<Void, Never>?
    @ObservationIgnored private var deadline: Task<Void, Never>?
    /// `message` 为 nil 的是还没落库、先念的一句
    @ObservationIgnored private var outgoing: (attempt: UUID, message: UUID?, task: Task<Void, Never>)?
    @ObservationIgnored private var ahead = VoiceReadAhead()
    @ObservationIgnored private var early: [String] = []
    /// 念过或跳过一次的回复：再来就是"再说一遍"，整条念
    @ObservationIgnored private var landed: Set<UUID> = []
    @ObservationIgnored private var delegations: Set<String> = []
    @ObservationIgnored private var inputPeak = 0.0
    @ObservationIgnored private var started = false

    enum Input {
        case line(VoiceLineEvent)
        case failed(Failure)
        case deadline
        case sent(UUID, Failure?)
        case muted(Bool)
        case hangUp
    }

    init(_ line: any VoiceLine, record: VoiceRecord, session: UUID = UUID()) {
        self.line = line
        self.record = record
        self.session = session
    }

    var phase: Phase {
        switch connection {
        case .connecting: return .connecting
        case .closing: return .closing
        case .finished(let end): return end
        case .ready: break
        }
        return assistantTurns.isEmpty ? .listening : .speaking
    }

    private var ready: Bool { if case .ready = connection { true } else { false } }
    var isLive: Bool { if case .finished = connection { false } else { true } }
    var canMute: Bool { ready && muting == nil && line.supportsMute }
    var canRepeat: Bool { ready }
    func hangUp() { inputs.continuation.yield(.hangUp) }

    func start() {
        guard !started else { return }
        started = true
        connection = .connecting
        Task { await run() }
    }

    func setMuted(_ muted: Bool) {
        guard canMute else { return }
        muting = Task { [inputs, line] in
            do { try await line.setMuted(muted); inputs.continuation.yield(.muted(muted)) }
            catch { if !Task.isCancelled { inputs.continuation.yield(.failed(Self.failure(error))) } }
        }
    }

    private func run() async {
        record.call = self
        do { try record.begin() }
        catch { await finish(.failed(Self.failure(error))); return }
        deadline = Task { [inputs] in
            do { try await Task.sleep(for: VoiceTiming.connection); inputs.continuation.yield(.deadline) }
            catch { }
        }
        line.connect { [inputs] in inputs.continuation.yield(.line($0)) }
        for await input in inputs.stream {
            if let end = handle(input) { await finish(end); return }
            drain()
        }
    }

    private func handle(_ input: Input) -> Phase? {
        switch input {
        case .hangUp: return .ended
        case .failed(let failure): return .failed(failure)
        case .deadline: if !ready { return .failed(.timedOut) }
        case .line(let event): return handle(event)
        case .sent(let attempt, let failure):
            guard let sent = outgoing, sent.attempt == attempt else { break }
            if let failure { return .failed(failure) }
            outgoing = nil
            guard let message = sent.message else { break }
            record.submitted(message)
            mark("cue-sent \(message)")
        case .muted(let muted): isMuted = muted; muting = nil
        }
        return nil
    }

    private func handle(_ event: VoiceLineEvent) -> Phase? {
        switch event {
        case .started:
            if case .connecting = connection {
                connection = .ready
                deadline?.cancel(); deadline = nil
                mark("listening")
            }
        case .sound(let event): return handle(event)
        case .failed(let failure): return .failed(failure)
        case .mark(let node): mark(node)
        case .delegation(let delegation):
            if record.submit(delegation, origin: VoiceSessionID(session)) {
                delegations.insert(delegation.id)
                mark("handoff \(delegation.id)")
            }
        case .turn(let id, let assistant, let done, let text):
            if done { mark("\(assistant ? "assistant" : "user")-said \(id) \(text)") }
            else if assistant { mark("assistant-turn \(id)") }
            if assistant {
                if done { assistantTurns.remove(id) } else { assistantTurns.insert(id) }
                waitingForResponse = false
            } else {
                waitingForResponse = done
                if !done {
                    userTurn = id
                    ahead.drop()
                    early = []
                }
                else if userTurn == id { userTurn = nil }
            }
        case .usage(let ms): audioMs = ms
        }
        return nil
    }

    private func handle(_ event: VoiceSound.Event) -> Phase? {
        switch event {
        case .connected: break
        case .ended(let reason): return reason == .hungUp ? .ended : .failed(.media(reason))
        case .sample(let side, let peak):
            let value = min(1, max(0, peak))
            if side == .input { inputSamples = Array((inputSamples + [value]).suffix(VoiceSound.sampleCount)) }
            else { outputSamples = Array((outputSamples + [value]).suffix(VoiceSound.sampleCount)) }
        case .level(let side, let loud, let peak):
            if side == .input { inputPeak = max(inputPeak, peak) }
            else { outputActive = loud }
            mark(loud ? "\(side.rawValue)-loud" : String(format: "%@-quiet peak=%.3f", side.rawValue, peak))
        }
        return nil
    }

    private func finish(_ end: Phase) async {
        if case .failed(let failure) = end { Self.log.error("voice call failed: \(String(describing: failure), privacy: .public)") }
        connection = .closing(end)
        muting?.cancel()
        deadline?.cancel()
        outgoing?.task.cancel()
        record.interrupted()
        await line.close()
        // 挂断前说的、关的时候才定稿的那句照样交给 Cue
        inputs.continuation.finish()
        for await input in inputs.stream { if case .line(.delegation(let last)) = input { record.submit(last, origin: VoiceSessionID(session)) } }
        connection = .finished(end)
        muting = nil
        deadline = nil
        outgoing = nil
        outputActive = false
        mark(String(format: "input-max %.3f", inputPeak))
        mark("end")
        ended()
    }

    func fail(_ failure: Failure) {
        if isLive { inputs.continuation.yield(.failed(failure)) }
    }

    func withdraw(_ message: UUID) {
        guard outgoing?.message == message else { return }
        outgoing?.task.cancel()
        outgoing = nil
    }

    func repeatReply(_ id: UUID, mediaSession: VoiceSessionID) throws -> VoiceCommandResult.Outcome {
        guard VoiceSessionID(session) == mediaSession, canRepeat else { return .rejected(reason: .originalMissing) }
        let outcome = try record.requeue(id)
        drain()
        return outcome
    }

    /// Cue 正在写的回答（答的是这通里的请求）。
    func writing(_ draft: String, round: Date, done: Bool, answering requests: [UUID]) {
        guard line.readsAhead, record.requests.contains(where: { $0.message.map(requests.contains) == true }),
              let text = ahead.next(draft, round: round, done: done) else { return }
        early.append(text)
        drain()
    }

    func drain() {
        // 自己念的那种，你说着话时先不交：这时到的回答等你说完再念
        guard ready, outgoing == nil, !(line.readsAhead && userTurn != nil) else { return }
        if !early.isEmpty {
            let text = early.removeFirst()
            return send(.say(text), message: nil, note: "cue-ahead \(text)")
        }
        guard let next = record.takeQueued(delegations: delegations) else { return }
        let id = next.message.id
        var text = next.text
        if line.readsAhead {
            // App 自己写的话（出错了）第一行说是什么，下面是原文，念出来没用
            let first = landed.insert(id).inserted
            text = if next.message.shownText != nil { text.components(separatedBy: "\n")[0] }
                else if first { ahead.rest(of: text) }
                else { VoiceReadAhead.speakable(text) }
            if text.isEmpty {
                record.submitted(id)
                mark("cue-sent \(id)")
                return drain()
            }
        }
        send(next.delegation.map { .reply(delegation: $0, text: text) } ?? .say(text), message: id,
             note: "cue-forward \(id) delegation=\(next.delegation ?? "session") \(text)")
    }

    private func send(_ readout: VoiceReadout, message: UUID?, note: String) {
        let attempt = UUID()
        let task = Task { [inputs, mark, line] in
            let timeout = Task {
                do { try await Task.sleep(for: .seconds(Speech.sendLimit)); inputs.continuation.yield(.sent(attempt, .timedOut)) }
                catch { }
            }
            defer { timeout.cancel() }
            do {
                mark(note)
                try await line.send(readout)
                try Task.checkCancellation()
                inputs.continuation.yield(.sent(attempt, nil))
            } catch {
                if !Task.isCancelled { inputs.continuation.yield(.sent(attempt, .closed(error.localizedDescription))) }
            }
        }
        outgoing = (attempt, message, task)
    }

    static func failure(_ error: Error) -> Failure {
        switch error {
        case let issue as VoiceIssue: .issue(issue)
        case VoiceSoundError.microphoneDenied: .microphoneDenied
        default: .other(error.localizedDescription)
        }
    }
}

extension VoiceCall.Phase {
    var isFailure: Bool { if case .failed = self { true } else { false } }
}
#endif
