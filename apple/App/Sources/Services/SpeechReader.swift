import AVFoundation
import CueStore

/// 系统朗读：一句一句合成，声音排进 `SpeechPort`，由通话自己的引擎放出来（回声消除才认得它）。合成比念快几十倍，第一声不用等整段。
final class SpeechReader {
    private let port: SpeechPort
    private let synthesizer = AVSpeechSynthesizer()
    private let written = SpeechFinish()
    private var waiting: [String] = []
    private var writing: AVSpeechUtterance?
    private var watching: Task<Void, Never>?
    /// 这一段里已经交来的全部文字；念完也留着，到下一段开始
    private(set) var reading = ""
    var changed: (_ reading: Bool) -> Void = { _ in }

    init(port: SpeechPort) {
        self.port = port
        written.finished = { [weak self] in self?.wrote($0) }
        synthesizer.delegate = written
    }

    var isReading: Bool { watching != nil }

    /// 第一次合成要装声音（实测 0.3 秒，之后 0.01 秒）：接通时先空合成一个字，不放出来
    func warm() {
        let utterance = AVSpeechUtterance(string: String(localized: "好"))
        utterance.voice = SpeechVoice.best(for: utterance.speechString)
        synthesizer.write(utterance) { _ in }
    }

    func say(_ text: String) {
        guard !text.isEmpty else { return }
        reading = isReading ? reading + text : text
        waiting.append(text)
        next()
        guard watching == nil else { return }
        watching = Task { [weak self] in
            while let self, writing != nil || !waiting.isEmpty || port.isPlaying {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
            self?.ended()
        }
        changed(true)
    }

    /// 只在念着时停得住：念完或停下就放开（`ended`），不留到下一段
    func hold(_ held: Bool) { port.hold(held && isReading) }

    /// 一声提示音，同样从通话的引擎放（系统界面音在手机录音中的会话里不响，也不进回声消除）
    func chime(_ sound: Sound) {
        do {
            let file = try AVAudioFile(forReading: sound.bundled), resampler = Resampler()
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { return }
            try file.read(into: buffer)
            if let samples = resampler.samples(buffer) { port.play(samples) }
        } catch { VoiceAudio.log.error("chime not played: \(String(describing: error), privacy: .public)") }
    }

    func stop() {
        guard isReading else { return }
        watching?.cancel()
        waiting = []
        writing = nil
        synthesizer.stopSpeaking(at: .immediate)
        port.silence()
        ended()
    }

    private func ended() {
        watching = nil
        port.hold(false)
        changed(false)
    }

    private func next() {
        guard writing == nil, !waiting.isEmpty else { return }
        let text = waiting.removeFirst(), utterance = AVSpeechUtterance(string: text)
        utterance.voice = SpeechVoice.best(for: text)
        writing = utterance
        let id = ObjectIdentifier(utterance), resampler = Resampler()
        synthesizer.write(utterance) { [weak self, port] buffer in
            guard let buffer = buffer as? AVAudioPCMBuffer, let samples = resampler.samples(buffer) else { return }
            // 系统在调用 write 的线程（这里是主线程）上回调；停下之后还可能补来几块
            MainActor.assumeIsolated { if let writing = self?.writing, ObjectIdentifier(writing) == id { port.play(samples) } }
        }
    }

    private func wrote(_ id: ObjectIdentifier) {
        guard let writing, ObjectIdentifier(writing) == id else { return }
        self.writing = nil
        next()
    }

    private nonisolated final class Resampler: @unchecked Sendable {
        private var converter: AVAudioConverter?

        func samples(_ buffer: AVAudioPCMBuffer) -> [Int16]? {
            guard buffer.frameLength > 0 else { return nil }
            if converter == nil {
                let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: VoiceAudio.rate, channels: 1, interleaved: true)!
                converter = AVAudioConverter(from: buffer.format, to: target)
                converter?.primeMethod = .none
            }
            guard let out = converter?.converted(buffer) else { return nil }
            return Array(UnsafeBufferPointer(start: out.int16ChannelData![0], count: Int(out.frameLength)))
        }
    }
}

/// 一句合成完（或被取消）在主线程上报一声。
nonisolated final class SpeechFinish: NSObject, AVSpeechSynthesizerDelegate {
    @MainActor var finished: (ObjectIdentifier) -> Void = { _ in }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { report(ObjectIdentifier(utterance)) }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { report(ObjectIdentifier(utterance)) }

    private func report(_ id: ObjectIdentifier) { Task { @MainActor in finished(id) } }
}

/// 念一段话用哪个系统声音：按这段话的文字认语言（有汉字就是中文），取装着的里头音质最好的。
/// 高音质的要用户自己在系统设置里下，App 下不了；给 Siri 选的声音不给别的 App 用，机械音（eloquence）不要。
enum SpeechVoice {
    static func best(for text: String) -> AVSpeechSynthesisVoice? {
        let chinese = text.unicodeScalars.contains { $0.properties.isIdeographic }
        let preferred = Locale.preferredLanguages.first { $0.hasPrefix("zh") == chinese }
        return best(language: chinese ? preferred.map(region) ?? "zh-CN" : preferred ?? "en-US")
    }

    private static func region(_ language: String) -> String {
        let locale = Locale(identifier: language)
        return switch locale.region?.identifier {
        case "HK": "zh-HK"
        case "TW": "zh-TW"
        default: locale.language.script == .hanTraditional ? "zh-TW" : "zh-CN"
        }
    }

    private static func best(language: String) -> AVSpeechSynthesisVoice? {
        let family = Locale(identifier: language).language.languageCode
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { Locale(identifier: $0.language).language.languageCode == family && !$0.identifier.contains("eloquence") && $0.voiceTraits.isEmpty }
            .max { ($0.language == language ? 1 : 0, $0.quality.rawValue) < ($1.language == language ? 1 : 0, $1.quality.rawValue) }
            ?? AVSpeechSynthesisVoice(language: language)
    }
}
