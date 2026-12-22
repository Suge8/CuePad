import AVFoundation
import CueStore
import Speech
import os

/// 系统听写（`SpeechAnalyzer`，全在本机，不上传）：一条流听完整通电话，说完一句交一句。
/// 判一句说完：声音静了 `pause`；环境吵得静不下来时，字停了 `stall` 也算。停顿从宽：Cue 答一句本来就要几秒，抢这几百毫秒听不出来，
/// 截断一句却要重说；接着说的下一句会并进 Cue 正在做的这一轮。
/// 静音里冒出来的字（实测安静的底噪偶尔认成“嗯”）不算：没听见过响声就丢掉。
final class SpeechListener {
    enum Event {
        /// 有响声了，还不知道是不是话
        case stirred
        case partial(String)
        /// 说完一句；报过 `partial` 就一定有，定稿时字被收回了就是空的
        case utterance(String)
        case failed(any Error)
    }

    static let pause: Duration = .seconds(1), stall: Duration = .milliseconds(2500)
    /// 定稿的字比 `finalize` 返回晚一点点到（实测 40 ms 内）
    private static let settle: Duration = .milliseconds(80)
    private let port: SpeechPort
    private var events: (Event) -> Void = { _ in }
    private var analyzer: SpeechAnalyzer?
    private var pump: SpeechPump?
    private var sounding: Task<Void, Never>?, transcribing: Task<Void, Never>?
    private var ending: Task<Void, Never>?
    private var finals = "", volatile = ""
    private var spoke = false, reported = false
    private var text: String { finals + volatile }

    init(port: SpeechPort) { self.port = port }

    func start(_ events: @escaping (Event) -> Void) async throws {
        self.events = events
        let (gates, gate) = AsyncStream<Bool>.makeStream()
        sounding = Task { [weak self] in for await loud in gates { self?.sounded(loud) } }
        if DebugHooks.voiceTranscript != nil {
            let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
            pump = SpeechPump(port: port, format: format, input: AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(1)).continuation, gate: gate)
            return
        }
        let transcriber = try await Self.transcriber()
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { throw VoiceIssue.speechUnsupported }
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .lingering))
        try await analyzer.prepareToAnalyze(in: format)
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        try await analyzer.start(inputSequence: stream)
        try Task.checkCancellation()
        self.analyzer = analyzer
        pump = SpeechPump(port: port, format: format, input: input, gate: gate)
        transcribing = Task { [weak self] in
            do { for try await result in transcriber.results { self?.heard(String(result.text.characters), final: result.isFinal) } }
            catch { if !Task.isCancelled { self?.events(.failed(error)) } }
        }
    }

    /// 说到一半或刚说完还没定稿的，当一句交出再关
    func close() async {
        sounding?.cancel()
        ending?.cancel()
        pump?.stop()
        if spoke {
            do {
                try await VoiceOperationScope().perform(within: Self.closing) { [analyzer, transcribing] in
                    try await analyzer?.finalizeAndFinishThroughEndOfInput()
                    await transcribing?.value
                }
            } catch { Self.log.error("last words not finalized: \(String(describing: error), privacy: .public)") }
            finish()
        }
        transcribing?.cancel()
        await analyzer?.cancelAndFinishNow()
        (analyzer, pump) = (nil, nil)
    }
    /// 定稿实测几十毫秒；等不到就交已经听出的字
    private static let closing: Duration = .seconds(1)

    private func sounded(_ loud: Bool) {
        if loud {
            spoke = true
            // 已经有字了又响：接着说的会有新字往后推，只是环境声就按字停了算
            if text.isEmpty { ending?.cancel() } else { end(after: Self.stall) }
            events(.stirred)
        } else if spoke {
            if let text = DebugHooks.voiceTranscript { heard(text, final: true) }
            end(after: Self.pause - .milliseconds(VoiceLevels.Gate.quietMs))
        }
    }

    private func heard(_ part: String, final: Bool) {
        guard spoke else { return }
        if final { finals += part; volatile = "" } else { volatile = part }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        reported = true
        events(.partial(text))
        if pump?.isLoud == true { end(after: Self.stall) }
    }

    private func end(after delay: Duration) {
        ending?.cancel()
        ending = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
                try await self?.analyzer?.finalize(through: nil)
                try await Task.sleep(for: Self.settle)
                self?.finish()
            } catch { if !(error is CancellationError) { self?.events(.failed(error)) } }
        }
    }

    private func finish() {
        let said = text.trimmingCharacters(in: .whitespacesAndNewlines), reported = reported
        (finals, volatile, spoke, self.reported) = ("", "", pump?.isLoud == true, false)
        if reported { events(.utterance(said)) }
    }

    private static var downloading: Task<Void, any Error>?
    /// 语言包在"连接中"里等它下这么久，比接通的时限短一截
    private static let downloadWait: Duration = .seconds(20)
    private static let log = Logger(subsystem: AppIdentity.id, category: "voice")

    /// 按系统的语言顺序取第一种能听写的。语言包没装就下，下好接着打这一通；没等到就请他稍后再打，接着下（下完系统留着，以后不再等）。
    private static func transcriber() async throws -> SpeechTranscriber {
        guard SpeechTranscriber.isAvailable else { throw VoiceIssue.speechUnsupported }
        var locale: Locale?
        for language in Locale.preferredLanguages where locale == nil {
            locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language))
        }
        guard let locale else { throw VoiceIssue.speechUnsupported }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        // 装着的也要问这一次：问了系统才登记这个 App 在用它，没登记时 `status` 报没装（实测）。装着就没有要下的
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) else { return transcriber }
        let download = downloading ?? Task {
            defer { downloading = nil }
            log.notice("speech model for \(locale.identifier, privacy: .public) downloading")
            try await request.downloadAndInstall()
        }
        downloading = download
        do { try await VoiceOperationScope().perform(within: downloadWait) { try await download.value } } catch {
            try Task.checkCancellation()
            log.error("speech model not ready: \(String(describing: error), privacy: .public)")
            throw VoiceIssue.speechDownloading
        }
        return transcriber
    }
}

/// 每 40 ms 把麦克风攒下的声音换成听写要的格式送进去，顺带判响与静。在自己的队列上，锁屏后界面不取电平时照样走。
private nonisolated final class SpeechPump: @unchecked Sendable {
    private let port: SpeechPort
    private let format: AVAudioFormat
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let gate: AsyncStream<Bool>.Continuation
    private let queue = DispatchQueue(label: "speech-pump", qos: .userInitiated)
    private let clock: any DispatchSourceTimer
    private let loud = OSAllocatedUnfairLock(initialState: false)
    // 只在 queue 上用
    private var converter: AVAudioConverter?
    private var level = VoiceLevels.Gate(interval: 40)

    var isLoud: Bool { loud.withLock { $0 } }

    init(port: SpeechPort, format: AVAudioFormat, input: AsyncStream<AnalyzerInput>.Continuation, gate: AsyncStream<Bool>.Continuation) {
        self.port = port
        self.format = format
        self.input = input
        self.gate = gate
        clock = DispatchSource.makeTimerSource(queue: queue)
        clock.setEventHandler { [weak self] in self?.tick() }
        clock.schedule(deadline: .now(), repeating: .milliseconds(40), leeway: .milliseconds(5))
        clock.resume()
    }

    func stop() {
        clock.cancel()
        queue.sync {}
        input.finish()
        gate.finish()
    }

    private func tick() {
        let (samples, rate) = port.take()
        guard !samples.isEmpty else { return }
        let peak = samples.reduce(0) { max($0, abs(Int($1))) }
        if let change = level.update(Double(peak) / Double(Int16.max)) {
            loud.withLock { $0 = change.loud }
            gate.yield(change.loud)
        }
        if converter?.inputFormat.sampleRate != rate {
            converter = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 1, interleaved: true).flatMap { AVAudioConverter(from: $0, to: format) }
            converter?.primeMethod = .none
        }
        guard let converter, let buffer = converter.converted(samples) else { return }
        input.yield(AnalyzerInput(buffer: buffer))
    }
}

nonisolated extension AVAudioConverter {
    /// 接着上一段往下换（不冲尾），一段进一段出
    func converted(_ samples: [Int16]) -> AVAudioPCMBuffer? {
        guard let source = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(samples.count)) else { return nil }
        source.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source.int16ChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        return converted(source)
    }

    func converted(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let capacity = AVAudioFrameCount(Double(source.frameLength) * outputFormat.sampleRate / inputFormat.sampleRate) + 64
        guard let target = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }
        nonisolated(unsafe) var given = false
        nonisolated(unsafe) let source = source
        var failure: NSError?
        convert(to: target, error: &failure) { _, status in
            status.pointee = given ? .noDataNow : .haveData
            defer { given = true }
            return given ? nil : source
        }
        return failure == nil && target.frameLength > 0 ? target : nil
    }
}
