import AVFoundation
import CueStore
import os
#if os(iOS)
import UIKit
#endif

/// 一通电话的声音，接到哪里由 `VoiceAudioPort` 定（WebRTC 或系统听写与朗读）；主线程开关，停了不复用。声源是 `VoiceFixture` 时上行由它送，下行看它的 `downlink`；
/// iOS 的音频会话与中断照常（中断与后台因此能在模拟器上验，`DebugScene+PhoneVoiceCall`）。
/// 麦克风走 AVAudioEngine，打开系统的语音处理（回声消除、降噪、自动增益），WebRTC 自己的那套关掉（`VoicePeer`）。
/// iOS 的音频会话只经 `VoiceAudioSession`：`start` 拿到、`stop` 交还，`start` 半途失败也交还。会话被系统收走即结束（`audioInterrupted`），
/// 不假装还在通。开了语音处理的引擎一开就自己停下并发一次配置变化（实测，iOS 27 模拟器：每台新引擎都这样，
/// 收到通知就另建新引擎因此会无限循环，每秒七八次）；换路由（蓝牙、耳机）或 Mac 换设备也是停下并发通知。
/// 停下就按此刻的硬件格式再开（两端怎么开见 `restart`）；重开抛错，或 `restartLimit` 内反复停，按 mediaFailed 结束。
/// 电平 50 ms 取一次，只给界面；iOS 进后台（含锁屏）就停，回前台接着取。
final class VoiceAudio {
    /// 一次渲染的帧数上限：引擎默认 4096，留余量。
    nonisolated private static let maximumFrames = 16_384
    /// 下行固定这个采样率；上行跟麦克风的硬件采样率（声源是文件时也用这个），接的那头自己重采样。
    nonisolated static let rate = 48_000.0
    private let device: any VoiceAudioPort
    private let fixture: VoiceFixture?
    private let levels = VoiceLevels()
    private let tones = VoiceTones()
    private var sounds = false, ready = false
    private var engine: AVAudioEngine?
    private var microphone: AVAudioSinkNode?
    private static let restartLimit = (count: 5, within: Duration.seconds(2))
    private var events: (VoiceSound.Event) -> Void = { _ in }
    private var watching: [Task<Void, Never>] = []
    private var metering: Task<Void, Never>?
    private var gates = (input: VoiceLevels.Gate(), output: VoiceLevels.Gate())
    #if os(iOS)
    private var session: VoiceAudioSession?
    private var visibility: [any NSObjectProtocol] = []
    #endif
    static let log = Logger(subsystem: AppIdentity.id, category: "voice")

    init(source: VoiceSound.Source, port: any VoiceAudioPort) {
        device = port
        if case .fixture(let fixture) = source { self.fixture = fixture } else { fixture = nil }
    }

    func start(_ events: @escaping (VoiceSound.Event) -> Void) throws {
        self.events = events
        guard let link = device.link else { throw VoiceSoundError.unavailable }
        do {
            #if os(iOS)
            session = try VoiceAudioSession { [weak self] in self?.events(.ended(.audioInterrupted)) }
            watchVisibility()
            if UIApplication.shared.applicationState != .background { meter() }
            #else
            meter()
            #endif
            try run(link)
        } catch {
            stop()
            throw error
        }
    }

    /// 对方开始听了，可以说话：响一声接通。`sounds` 是设置里的音效，关着就一路不响
    func ready(sounds: Bool) {
        guard !ready else { return }
        (ready, self.sounds) = (true, sounds)
        play(.connect)
    }

    func play(_ sound: Sound) { if sounds { tones.play(sound.samples) } }

    /// 挂断：声音当即停住。响过接通的响一声结束，放完才关引擎
    func close() async {
        if sounds, engine?.isRunning ?? (fixture != nil) {
            let samples = Sound.hangup.samples
            tones.close(with: samples)
            try? await Task.sleep(for: .seconds(Double(samples.count) / Self.rate) + Self.closingTail)
        }
        stop()
    }
    /// 最后一段交给硬件到真的响完
    private static let closingTail: Duration = .milliseconds(60)

    private func stop() {
        watching.forEach { $0.cancel() }
        watching = []
        metering?.cancel()
        metering = nil
        fixture?.stop()
        engine?.stop()
        engine = nil
        microphone = nil
        #if os(iOS)
        visibility.forEach(NotificationCenter.default.removeObserver)
        visibility = []
        session?.end()
        session = nil
        #endif
    }

    private func run(_ link: VoiceAudioLink) throws {
        if let fixture, fixture.downlink != .speaker {
            device.reconfigured(inputRate: Self.rate)
            return fixture.start(link: link, levels: levels, tones: tones)
        }
        try build(link)
        fixture?.start(link: link, levels: levels, tones: tones)
        let changes = NotificationCenter.default.notifications(named: .AVAudioEngineConfigurationChange)
        watching.append(Task {
            var restarts: [ContinuousClock.Instant] = []
            for await _ in changes {
                guard let engine, !engine.isRunning else { continue }
                let now = ContinuousClock.now
                restarts = restarts.filter { now - $0 < Self.restartLimit.within } + [now]
                guard restarts.count <= Self.restartLimit.count else {
                    Self.log.error("Voice audio keeps stopping: \(restarts.count) restarts within \(Self.restartLimit.within, privacy: .public)")
                    return events(.ended(.mediaFailed))
                }
                do {
                    let rate = try restart(engine, link: link)
                    Self.log.notice("Voice audio restarted, input \(rate, privacy: .public) Hz")
                } catch {
                    Self.log.error("Voice audio restart failed: \(String(describing: error), privacy: .public)")
                    return events(.ended(.mediaFailed))
                }
            }
        })
    }

    private func meter() {
        guard metering == nil else { return }
        _ = levels.input.take()
        _ = levels.output.take()
        metering = Task { [levels] in
            while (try? await Task.sleep(for: VoiceLevels.Gate.interval)) != nil {
                let heard = levels.input.take(), said = levels.output.take()
                events(.sample(.input, peak: heard))
                events(.sample(.output, peak: said))
                if let change = gates.input.update(heard) { events(.level(.input, loud: change.loud, peak: change.peak)) }
                if let change = gates.output.update(said) { events(.level(.output, loud: change.loud, peak: change.peak)) }
            }
        }
    }

    #if os(iOS)
    private func watchVisibility() {
        let center = NotificationCenter.default
        visibility = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.metering?.cancel()
                    self?.metering = nil
                }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.meter() }
            },
        ]
    }
    #endif

    /// iOS 开语音处理会让引擎自停、新建的又自停而循环，所以重开同一台；Mac 新建引擎才跟随换掉的设备，同一台重开在 Mac 上没验证过。
    private func restart(_ engine: AVAudioEngine, link: VoiceAudioLink) throws -> Double {
        #if os(iOS)
        try start(engine, link: link)
        #else
        try build(link)
        #endif
    }

    @discardableResult
    private func build(_ link: VoiceAudioLink) throws -> Double {
        engine?.stop()
        microphone = nil
        let engine = AVAudioEngine()
        if fixture == nil {
            try engine.inputNode.setVoiceProcessingEnabled(true)
            engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        } else {
            engine.mainMixerNode.outputVolume = 0
        }
        let output = Self.speaker(link: link, levels: levels, tones: tones)
        engine.attach(output)
        try engine.link(output, to: engine.mainMixerNode, format: Self.format)
        self.engine = engine
        return try start(engine, link: link)
    }

    /// 麦克风这一路按此刻的硬件格式重接（换格式后旧连接的格式不再成立，收声节点按格式取声道），告诉接的那头新采样率，再开。返回上行采样率。
    private func start(_ engine: AVAudioEngine, link: VoiceAudioLink) throws -> Double {
        var inputRate = Self.rate
        if fixture == nil {
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            inputRate = format.sampleRate
            #if os(macOS)
            // 语音处理要两侧采样率一致，否则启动报 -10875。Mac 上实测：DGM20 USB 麦克风 + 内建扬声器时收声侧 48000、放声侧默认 44100；
            // 声道数不必一致（4 对 2 照常开）。放声侧的硬件格式此时读作 0 声道，声道数取它现接的。
            // 只在 Mac 改接：iOS 真机按现有接法已接通，这样改接没在真机上验过。
            let channels = engine.outputNode.inputFormat(forBus: 0).channelCount
            guard let speaker = AVAudioFormat(standardFormatWithSampleRate: inputRate, channels: channels) else { throw VoiceSoundError.unavailable }
            try engine.link(engine.mainMixerNode, to: engine.outputNode, format: speaker)
            #endif
            if let microphone { engine.detach(microphone) }
            let sink = Self.microphone(format: format, link: link, levels: levels, tones: tones)
            engine.attach(sink)
            try engine.link(input, to: sink, format: format)
            microphone = sink
        }
        device.reconfigured(inputRate: inputRate)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            Self.log.error("Voice audio start failed: \(Self.formats(engine), privacy: .public): \(String(describing: error), privacy: .public)")
            throw error
        }
        return inputRate
    }

    /// 两侧的硬件格式（设备本身的；语音处理起不来时节点上读到的硬件格式是 0 声道 0 Hz，没用）与交给语音处理的格式。
    private static func formats(_ engine: AVAudioEngine) -> String {
        func shown(_ format: AVAudioFormat) -> String { "\(format.channelCount)ch \(Int(format.sampleRate))Hz" }
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        let hardware = (input: "\(session.inputNumberOfChannels)ch \(Int(session.sampleRate))Hz",
                        output: "\(session.outputNumberOfChannels)ch \(Int(session.sampleRate))Hz")
        #else
        let hardware = (input: device(kAudioHardwarePropertyDefaultInputDevice, scope: kAudioObjectPropertyScopeInput),
                        output: device(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeOutput))
        #endif
        return "input hw \(hardware.input) client \(shown(engine.inputNode.outputFormat(forBus: 0))), "
            + "output hw \(hardware.output) client \(shown(engine.outputNode.inputFormat(forBus: 0)))"
    }

    #if os(macOS)
    private static func device(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope) -> String {
        func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
            AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        }
        var id = AudioObjectID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioObjectID>.size)
        var target = address(selector)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &target, 0, nil, &size, &id)
        var rate = Float64(0)
        size = UInt32(MemoryLayout<Float64>.size)
        target = address(kAudioDevicePropertyNominalSampleRate)
        AudioObjectGetPropertyData(id, &target, 0, nil, &size, &rate)
        target = address(kAudioDevicePropertyStreamConfiguration, scope)
        size = 0
        AudioObjectGetPropertyDataSize(id, &target, 0, nil, &size)
        let raw = UnsafeMutableRawPointer.allocate(byteCount: max(Int(size), MemoryLayout<AudioBufferList>.size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let list = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        list.pointee.mNumberBuffers = 0
        AudioObjectGetPropertyData(id, &target, 0, nil, &size, raw)
        let channels = UnsafeMutableAudioBufferListPointer(list).reduce(0) { $0 + Int($1.mNumberChannels) }
        return "\(channels)ch \(Int(rate))Hz"
    }
    #endif

    nonisolated private static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 1, interleaved: true)!

    nonisolated private static func speaker(link: VoiceAudioLink, levels: VoiceLevels, tones: VoiceTones) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { silence, timestamp, frames, buffers in
            var flags = AudioUnitRenderActionFlags()
            let status = tones.render(link, levels: levels, flags: &flags, timestamp: timestamp, frames: frames, buffers: buffers)
            silence.pointee = ObjCBool(flags.contains(.unitRenderAction_OutputIsSilence))
            return status
        }
    }

    nonisolated private static func microphone(format: AVAudioFormat, link: VoiceAudioLink, levels: VoiceLevels, tones: VoiceTones) -> AVAudioSinkNode {
        let scratch = Scratch()
        let stride = format.isInterleaved ? Int(format.channelCount) : 1
        return AVAudioSinkNode { timestamp, frames, buffers in
            guard !tones.isClosing, let data = buffers.pointee.mBuffers.mData else { return noErr }
            let samples = data.assumingMemoryBound(to: Float.self)
            let count = min(Int(frames), scratch.samples.count)
            for index in 0..<count { scratch.samples[index] = Int16(max(-1, min(1, samples[index * stride])) * Float(Int16.max)) }
            let input = UnsafeBufferPointer(rebasing: scratch.samples[0..<count])
            levels.input.record(input)
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 1, mDataByteSize: UInt32(count * 2), mData: UnsafeMutableRawPointer(scratch.samples.baseAddress)))
            var flags = AudioUnitRenderActionFlags()
            return link.deliver(&flags, timestamp, UInt32(count), &list)
        }
    }

    private nonisolated final class Scratch: @unchecked Sendable {
        let samples = UnsafeMutableBufferPointer<Int16>.allocate(capacity: VoiceAudio.maximumFrames)
        deinit { samples.deallocate() }
    }
}

private extension AVAudioEngine {
    /// 27 起只留会抛错的连接，26 只有不抛错的那个。
    func link(_ source: AVAudioNode, to target: AVAudioNode, format: AVAudioFormat) throws {
        if #available(iOS 27, macOS 27, *) { try connectNode(source, to: target, format: format) }
        else { connect(source, to: target, format: format) }
    }
}
