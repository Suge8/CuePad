import AudioToolbox

/// 一通电话的声音里两端共用的词：声源、两侧、界面要的电平与结局。
enum VoiceSound {
    static let sampleCount = 36
    enum Source { case microphone, fixture(VoiceFixture) }
    enum Side: String { case input, output }
    enum Event: Equatable {
        case connected
        case ended(VoiceEndReason)
        case level(Side, loud: Bool, peak: Double)
        case sample(Side, peak: Double)
    }
}

enum VoiceSoundError: Error { case microphoneDenied, unavailable }

/// `VoiceAudio` 的引擎接到哪里：麦克风的声音交给它，扬声器的声音向它要。两块都在实时线程上调，单声道 Int16。
nonisolated protocol VoiceAudioPort: Sendable {
    /// 还没准备好时为 nil
    var link: VoiceAudioLink? { get }
    /// 引擎按新硬件格式重建后、开始前调，实时回调此后可能换线程
    func reconfigured(inputRate: Double)
}

nonisolated struct VoiceAudioLink: @unchecked Sendable {
    typealias Block = (UnsafeMutablePointer<AudioUnitRenderActionFlags>, UnsafePointer<AudioTimeStamp>, UInt32, UnsafeMutablePointer<AudioBufferList>) -> OSStatus
    let playout: Block
    let deliver: Block
}
