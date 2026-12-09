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

    init(_ tone: AlertTone) {
        switch tone {
        case .ask: self = .ask
        case .done: self = .done
        }
    }

    var bundled: URL { Bundle.main.url(forResource: rawValue, withExtension: "caf")! }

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
