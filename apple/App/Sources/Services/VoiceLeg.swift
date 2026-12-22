import Foundation
import Observation

nonisolated enum VoiceTiming {
    static let connection: Duration = .seconds(30)
    static let send: Duration = .seconds(2)
    static let relinkGrace: Duration = .seconds(15)
    /// 写进连接、最后却没送到的话，最晚这么久以内会有新连接可以重送
    static let resend = Relay.silenceLimit + relinkGrace
}

@Observable final class VoiceLeg {
    let session: VoiceSessionID
    var link: VoiceLink?
    var connected = false
    @ObservationIgnored let scope = VoiceOperationScope()
    @ObservationIgnored var depart: (VoiceEndReason) async -> Void = { _ in }
    @ObservationIgnored private var spoken: [(number: Int, at: ContinuousClock.Instant, speech: VoiceSpeech)] = []
    @ObservationIgnored private var said = 0
    @ObservationIgnored private var heard = 0
    @ObservationIgnored private var speaking: Task<Void, Never>?

    init(session: VoiceSessionID, link: VoiceLink? = nil) {
        self.session = session
        self.link = link
    }

    func carries(local: VoiceEndpoint?, peer: VoiceEndpoint?) -> Bool {
        guard case .bound(let bound, let other)? = link else { return false }
        return (local == nil || bound == local) && (peer == nil || other == peer)
    }

    func closed(_ reason: VoiceEndReason, signaling: (any VoiceSignaling)?, canWait: Bool = true) async {
        guard case .bound(_, let peer)? = link else { return }
        if connected, canWait, VoiceLink.canRelink(after: reason), let signaling { return relink(peer.device, reason: reason, signaling: signaling) }
        await depart(reason)
    }

    func rebind(_ header: VoiceSignalHeader, signaling: (any VoiceSignaling)?) -> Bool {
        guard header.session == session, let link, header.sender.device == link.peerDevice else { return false }
        let pair = VoiceLink.bound(local: header.recipient, peer: header.sender)
        guard link != pair else { return false }
        self.link = pair
        send(spoken[...], signaling: signaling)
        return true
    }

    /// 交一句系统语音的字给对方，按先后送，不丢不重：写进连接不等于送到（换网后旧连接要过 `Relay.silenceLimit` 才报断，那段时间写的都没了），
    /// 所以每句编号留着，接回来时把可能丢的重送一遍，对方丢掉听过的（`hears`）。一直接不回来就按断线结束（`depart`）。
    func speak(_ speech: VoiceSpeech, signaling: (any VoiceSignaling)?) {
        let oldest = ContinuousClock.now - VoiceTiming.resend
        spoken.removeAll { $0.at < oldest }
        said += 1
        spoken.append((said, .now, speech))
        send(spoken.suffix(1), signaling: signaling)
    }

    func hears(_ number: Int) -> Bool {
        guard number > heard else { return false }
        heard = number
        return true
    }

    private func send(_ speeches: ArraySlice<(number: Int, at: ContinuousClock.Instant, speech: VoiceSpeech)>, signaling: (any VoiceSignaling)?) {
        guard let signaling, case .bound(_, let peer)? = link, !speeches.isEmpty else { return }
        let before = speaking
        speaking = scope.spawn { [session] in
            await before?.value
            do { try await Self.send(speeches, session: session, to: peer, signaling: signaling) } catch { AppServices.log.info("Speech held until relinked: \(String(describing: error), privacy: .public)") }
        }
    }

    var holdsWords: Bool { spoken.contains { if case .said = $0.speech { true } else { false } } }

    /// 把可能还没送到的都送一遍
    func flush(to peer: VoiceEndpoint, signaling: any VoiceSignaling) async throws {
        try await Self.send(spoken[...], session: session, to: peer, signaling: signaling)
    }

    private static func send(_ speeches: ArraySlice<(number: Int, at: ContinuousClock.Instant, speech: VoiceSpeech)>, session: VoiceSessionID, to peer: VoiceEndpoint,
                             signaling: any VoiceSignaling) async throws {
        for item in speeches { try await signaling.sendVoice(.media(signal: .speech(number: item.number, value: item.speech)), session: session, to: peer) }
    }

    private func relink(_ peer: VoiceDeviceID, reason: VoiceEndReason, signaling: any VoiceSignaling) {
        let until = ContinuousClock.now + VoiceTiming.relinkGrace
        link = .relinking(peer: peer, until: until, reason: reason)
        AppServices.log.notice("Voice signaling lost (\(reason.rawValue, privacy: .public)), waiting for the peer")
        scope.spawn { [self] in
            await Self.reach(peer, until: until, signaling: signaling, done: { self.link?.isBound == true }) { signaling, endpoint in
                try await signaling.sendVoice(.media(signal: .resume(ask: true)), session: self.session, to: endpoint)
            }
            guard link?.isBound == false, !Task.isCancelled else { return }
            await depart(reason)
        }
    }

    static func reach(_ device: VoiceDeviceID, until: ContinuousClock.Instant, signaling: any VoiceSignaling, done: () -> Bool,
                      send: @escaping (any VoiceSignaling, VoiceEndpoint) async throws -> Void) async {
        while !done(), !Task.isCancelled, ContinuousClock.now < until {
            if case .ready = signaling.voiceAvailability {
                let attempt = VoiceOperationScope()
                do { try await attempt.perform(within: until - .now) { try await send(signaling, try await signaling.resolveVoicePeer(device)) } }
                catch { AppServices.log.info("Voice relink attempt: \(String(describing: error), privacy: .public)") }
                attempt.end()
            }
            guard !done() else { return }
            try? await Task.sleep(until: min(.now + .seconds(1), until), clock: .continuous)
        }
    }
}
