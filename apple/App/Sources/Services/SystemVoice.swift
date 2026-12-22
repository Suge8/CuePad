import AVFoundation
import CueStore

/// 系统语音：苹果的听写听（`SpeechListener`）、苹果的朗读念（`SpeechReader`），声音由 `VoiceAudio` 进出（回声消除在那里）。一通电话一份，不复用。
/// Mac 自己的通话与手机打来的那端用同一份：手机上听写、朗读都在手机上，传给 Mac 的只有字。
/// 正在念时一有响声先停在原处，听出是话才丢掉没念的，Cue 手上的事照做；`hold` 内没听出话（咳嗽、关门）就接着念。
/// 白停了 `falseHoldLimit` 次说明这里吵或回声没消干净，这一通不再一响就停，只在听出话时停。
final class SystemVoice {
    enum Event {
        case began
        case said(String)
        /// 插进来的只是叫它别念了：停念就是答复，不交给 Cue
        case hushed
        case reading(Bool)
        case sound(VoiceSound.Event)
        case failed(any Error)
    }

    private let source: VoiceSound.Source
    private let port = SpeechPort()
    private let audio: VoiceAudio
    private let listener: SpeechListener
    private let reader: SpeechReader
    private var events: (Event) -> Void = { _ in }
    private var speaking = false, interrupted = false
    /// 这阵响声是它念着的时候起的：字要到念完之后才认出来，仍可能是话尾的回声
    private var overlapping = false
    private var holding: Task<Void, Never>?
    private var falseHolds = 0
    private static let hold: Duration = .milliseconds(1200), falseHoldLimit = 2

    init(source: VoiceSound.Source) {
        self.source = source
        audio = VoiceAudio(source: source, port: port)
        listener = SpeechListener(port: port)
        reader = SpeechReader(port: port)
    }

    /// 返回时已经在听
    func start(_ events: @escaping (Event) -> Void) async throws {
        if case .microphone = source, !(await AVAudioApplication.requestRecordPermission()) { throw VoiceSoundError.microphoneDenied }
        try await listener.start { [weak self] in self?.heard($0) }
        try Task.checkCancellation()
        self.events = events
        reader.changed = { events(.reading($0)) }
        try audio.start { events(.sound($0)) }
        reader.warm()
    }

    /// 你说着话时到的，只会是你开口前刚交出来、还在路上的那句（开口后通话不再交，`VoiceCall.drain`）：和停下的那段一样不念
    func say(_ text: String) { if !speaking { reader.say(text) } }

    func ready(sounds: Bool) { audio.ready(sounds: sounds) }

    func setMuted(_ muted: Bool) { port.setMuted(muted) }

    /// 挂断：不再念；说到这里的那句定稿交出去，再收场
    func close() async {
        reader.changed = { _ in }
        holding?.cancel()
        reader.stop()
        async let closed: Void = audio.close()
        await listener.close()
        events = { _ in }
        await closed
    }

    private func heard(_ event: SpeechListener.Event) {
        switch event {
        case .failed(let error): events(.failed(error))
        case .stirred:
            overlapping = reader.isReading
            guard reader.isReading, !speaking, holding == nil, falseHolds < Self.falseHoldLimit else { return }
            reader.hold(true)
            holding = Task { [weak self] in
                do { try await Task.sleep(for: Self.hold) } catch { return }
                self?.falseHolds += 1
                self?.holding = nil
                self?.reader.hold(false)
            }
        case .partial(let text):
            guard !speaking, !echoes(text) else { return }
            begin()
        case .utterance(let text):
            if !speaking {
                guard !text.isEmpty else { return }
                // 从头到尾都是它正在念的字：漏进麦克风的回声。短的可能正是你在答它刚问的那几个字，算你说的
                guard !echoes(text) || text.bareWords.count < 6 else { return }
                begin()
            }
            let hushed = text.isEmpty || interrupted && Self.hushes.contains(text.bareWords)
            (speaking, interrupted) = (false, false)
            if !hushed { audio.play(.send) }
            events(hushed ? .hushed : .said(text))
        }
    }

    private func begin() {
        speaking = true
        holding?.cancel()
        holding = nil
        interrupted = reader.isReading
        reader.stop()
        events(.began)
    }

    private func echoes(_ text: String) -> Bool { (reader.isReading || overlapping) && reader.reading.bareWords.contains(text.bareWords) }

    private static let hushes: Set<String> = [
        "停", "停停", "停下", "停一下", "别说了", "别念了", "不用说了", "不用念了", "好", "好的", "好了", "行", "行了", "可以", "可以了", "嗯", "知道了", "我知道了", "明白了",
        "stop", "stopit", "ok", "okay", "enough", "gotit", "thanks", "alright",
    ]
}

extension String {
    /// 只留字与数，比两句话是不是同一句用：听写的标点、空格每次不一样
    var bareWords: String { String(lowercased().filter { $0.isLetter || $0.isNumber }) }
}
