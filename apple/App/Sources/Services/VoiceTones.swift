import AudioToolbox
import Synchronization

/// 通话自己的提示音（接通、听清了一句、结束），混进通话的下行一起放：回声消除认得它，手机录音中的会话里也响；系统界面音两样都做不到。
/// 混在取电平之后：界面上的波形只跟着人声动。
nonisolated final class VoiceTones: Sendable {
    private struct State {
        var samples: [Int16] = []
        var at = 0
        var closing = false
    }
    private let state = Mutex(State())

    func play(_ samples: [Int16]) { state.withLock { if !$0.closing { ($0.samples, $0.at) = (samples, 0) } } }

    /// 从现在起两头都不再走声音，只把这一声放完
    func close(with samples: [Int16]) { state.withLock { $0 = State(samples: samples, closing: true) } }

    var isClosing: Bool { state.withLock { $0.closing } }

    /// 实时线程上取一段下行
    func render(_ link: VoiceAudioLink, levels: VoiceLevels, flags: inout AudioUnitRenderActionFlags, timestamp: UnsafePointer<AudioTimeStamp>,
                frames: UInt32, buffers: UnsafeMutablePointer<AudioBufferList>) -> OSStatus {
        guard let data = buffers.pointee.mBuffers.mData?.assumingMemoryBound(to: Int16.self) else { return noErr }
        let output = UnsafeMutableBufferPointer(start: data, count: Int(frames))
        if isClosing { flags.insert(.unitRenderAction_OutputIsSilence) } else {
            let status = link.playout(&flags, timestamp, frames, buffers)
            guard status == noErr else { return status }
        }
        if flags.contains(.unitRenderAction_OutputIsSilence) { output.update(repeating: 0) }
        levels.output.record(UnsafeBufferPointer(output))
        state.withLock { state in
            let count = min(output.count, state.samples.count - state.at)
            guard count > 0 else { return }
            for index in 0..<count { output[index] = Int16(clamping: Int32(output[index]) + Int32(state.samples[state.at + index])) }
            state.at += count
            flags.remove(.unitRenderAction_OutputIsSilence)
        }
        return noErr
    }
}
