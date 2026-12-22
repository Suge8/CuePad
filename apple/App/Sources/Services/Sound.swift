import AVFoundation
import AudioToolbox
import CueStore

nonisolated enum Sound: String, Sendable {
    case ask, done
    case send
    case check
    case act
    case undo
    case fail
    case drop
    /// 只从通话自己的引擎放（`VoiceAudio.play`）
    case connect, hangup

    init(_ tone: AlertTone) {
        switch tone {
        case .ask: self = .ask
        case .done: self = .done
        }
    }

    var bundled: URL { Bundle.main.url(forResource: rawValue, withExtension: "caf")! }

    /// 按通话引擎的格式取：全部声音都是 48 kHz 单声道（`design/tools/sounds.py`）
    var samples: [Int16] {
        let file = try! AVAudioFile(forReading: bundled, commonFormat: .pcmFormatInt16, interleaved: true)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try! file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.int16ChannelData![0], count: Int(buffer.frameLength)))
    }

    @MainActor private static var loaded: [Sound: SystemSoundID] = [:]

    /// 走系统的界面音：Mac 听"声音 › 播放用户界面声音效果"与提示音量，手机与 iPad 听静音键。专注模式管不到它。
    @MainActor fileprivate func play() {
        if Self.loaded[self] == nil {
            var id: SystemSoundID = 0
            AudioServicesCreateSystemSoundID(bundled as CFURL, &id)
            #if os(macOS)
            // 提示音（等你、做完）不算界面音效：系统里"播放用户界面声音效果"关着时界面音不响，提示照样要响，仍按提示音量
            if self == .ask || self == .done {
                var uiSound: UInt32 = 0
                AudioServicesSetProperty(
                    kAudioServicesPropertyIsUISound, UInt32(MemoryLayout<SystemSoundID>.size), &id, UInt32(MemoryLayout<UInt32>.size), &uiSound)
            }
            #endif
            Self.loaded[self] = id
        }
        if let id = Self.loaded[self] { AudioServicesPlaySystemSound(id) }
    }
}

extension AppSettings {
    func play(_ sound: Sound) {
        if sounds { sound.play() }
    }
}
