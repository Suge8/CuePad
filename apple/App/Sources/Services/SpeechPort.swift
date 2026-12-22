import AVFoundation
import Synchronization

/// 系统听写与朗读这一侧的声音进出（`VoiceAudioPort`）：麦克风的声音攒在这里等 `SpeechListener` 来取，要念的声音排在这里由扬声器取走。
/// 两块回调在实时线程上：缓冲先留够容量，锁里只搬数据。
nonisolated final class SpeechPort: VoiceAudioPort {
    private struct State {
        var heard: [Int16] = []
        var inputRate = VoiceAudio.rate
        var muted = false
        var speech: [Int16] = []
        var at = 0
        var held = false
    }
    /// 取的人每 40 ms 来一次，留一秒；取的人停了就丢新的，不在实时线程上扩容
    private static let capacity = 96_000
    private let state = Mutex(State())

    init() { state.withLock { $0.heard.reserveCapacity(Self.capacity) } }

    var link: VoiceAudioLink? {
        VoiceAudioLink(playout: { [self] flags, _, frames, buffers in
            guard let out = buffers.pointee.mBuffers.mData?.assumingMemoryBound(to: Int16.self) else { return noErr }
            let count = Int(frames)
            let given = state.withLock { state in
                let given = state.held ? 0 : min(count, state.speech.count - state.at)
                state.speech.withUnsafeBufferPointer { if given > 0 { out.update(from: $0.baseAddress! + state.at, count: given) } }
                state.at += given
                return given
            }
            if given < count { (out + given).update(repeating: 0, count: count - given) }
            if given == 0 { flags.pointee.insert(.unitRenderAction_OutputIsSilence) }
            return noErr
        }, deliver: { [self] _, _, frames, buffers in
            guard let input = buffers.pointee.mBuffers.mData?.assumingMemoryBound(to: Int16.self) else { return noErr }
            state.withLock { state in
                guard state.heard.count + Int(frames) <= Self.capacity else { return }
                if state.muted { state.heard.append(contentsOf: repeatElement(0, count: Int(frames))) }
                else { state.heard.append(contentsOf: UnsafeBufferPointer(start: input, count: Int(frames))) }
            }
            return noErr
        })
    }

    func reconfigured(inputRate: Double) {
        state.withLock {
            $0.inputRate = inputRate
            $0.heard.removeAll(keepingCapacity: true)
        }
    }

    func take() -> (samples: [Int16], rate: Double) {
        state.withLock { state in
            let samples = Array(state.heard)
            state.heard.removeAll(keepingCapacity: true)
            return (samples, state.inputRate)
        }
    }

    func setMuted(_ muted: Bool) { state.withLock { $0.muted = muted } }

    var isPlaying: Bool { state.withLock { $0.at < $0.speech.count } }

    func play(_ samples: [Int16]) {
        state.withLock { state in
            if state.at == state.speech.count { state.speech = []; state.at = 0 }
            state.speech += samples
        }
    }

    /// 停在原处，放开就从那里接着念
    func hold(_ held: Bool) { state.withLock { $0.held = held } }

    func silence() { state.withLock { ($0.speech, $0.at, $0.held) = ([], 0, false) } }
}
