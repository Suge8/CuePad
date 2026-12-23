#if os(macOS)
import Foundation

/// 这台 Mac 上的系统语音（`SystemVoice`）当通话的那一头。
final class SystemLine: VoiceLine {
    private let voice: SystemVoice
    private var turns = SystemTurns()
    private var starting: Task<Void, Never>?
    let isHere = true
    let readsAhead = true
    let supportsMute = true

    init(source: VoiceSound.Source) { voice = SystemVoice(source: source) }

    func connect(_ received: @escaping (VoiceLineEvent) -> Void) {
        let heard: (SystemVoice.Event) -> Void = { [weak self] in self?.pass($0, to: received) }
        starting = Task { [voice] in
            do {
                try await voice.start(heard)
                received(.started)
            } catch { if !Task.isCancelled { received(.failed(VoiceCall.failure(error))) } }
        }
    }

    private func pass(_ event: SystemVoice.Event, to received: (VoiceLineEvent) -> Void) {
        switch event {
        case .began: turns.began().forEach(received)
        case .said(let text): turns.said(text).forEach(received)
        case .hushed: turns.hushed().forEach(received)
        case .reading(let reading): turns.reading(reading).forEach(received)
        case .sound(let sound): received(.sound(sound))
        case .failed(let error): received(.failed(VoiceCall.failure(error)))
        }
    }

    func ready(sounds: Bool) { voice.ready(sounds: sounds) }
    func send(_ readout: VoiceReadout) async throws { voice.say(readout.text) }
    func setMuted(_ muted: Bool) async throws { voice.setMuted(muted) }
    func close() async {
        starting?.cancel()
        await starting?.value
        await voice.close()
    }
}

/// 听到的、念出的编成通话认的回合：你说一句是一回，念完一段是一回。
struct SystemTurns {
    private var yours = UUID().uuidString, reply = UUID().uuidString

    mutating func began() -> [VoiceLineEvent] {
        yours = UUID().uuidString
        return [.turn(id: yours, assistant: false, done: false, text: "")]
    }

    func said(_ text: String) -> [VoiceLineEvent] {
        [.turn(id: yours, assistant: false, done: true, text: text), .delegation(VoiceDelegation(id: yours, turn: yours, text: text))]
    }

    /// 停念就是答复：用一个空的回合答了，界面不再等回应
    func hushed() -> [VoiceLineEvent] {
        [.turn(id: yours, assistant: false, done: true, text: ""), .turn(id: yours, assistant: true, done: true, text: "")]
    }

    mutating func reading(_ reading: Bool) -> [VoiceLineEvent] {
        if reading { reply = UUID().uuidString }
        return [.turn(id: reply, assistant: true, done: !reading, text: "")]
    }
}

/// 手机打来的系统语音：听写、朗读都在手机上（`SystemVoiceMedia`），与它之间只传字，走通话信令那条端到端加密的连接。
final class RemoteSystemLine: VoiceLine {
    private let phone: VoiceRemoteMedia
    private var turns = SystemTurns()
    private var opening: Task<Void, Never>?
    let isHere = false
    let readsAhead = true
    let supportsMute = false

    init(phone: VoiceRemoteMedia) { self.phone = phone }

    func connect(_ received: @escaping (VoiceLineEvent) -> Void) {
        phone.onEvent = { received($0 == .connected ? .started : .sound($0)) }
        phone.onSpeech = { [weak self] speech in
            guard let self else { return }
            switch speech {
            case .began: turns.began().forEach(received)
            case .said(let text): turns.said(text).forEach(received)
            case .hushed: turns.hushed().forEach(received)
            case .reading(let on): turns.reading(on).forEach(received)
            case .say: break
            }
        }
        opening = Task { [phone] in
            do { try await phone.accept(answer: "") }
            catch { if !Task.isCancelled { received(.failed(VoiceCall.failure(error))) } }
        }
    }

    func ready(sounds: Bool) { phone.ready(sounds: sounds) }

    func send(_ readout: VoiceReadout) async throws {
        phone.leg.speak(.say(text: readout.text), signaling: phone.signaling)
    }

    func setMuted(_ muted: Bool) async throws { try await phone.setMuted(muted) }

    func close() async {
        opening?.cancel()
        await phone.close()
    }
}
#endif
