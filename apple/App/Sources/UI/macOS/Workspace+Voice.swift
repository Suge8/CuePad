#if os(macOS)
import Foundation

extension Workspace {
    func toggleVoiceCall(source: VoiceSound.Source = .microphone) {
        if let voice, voice.isLive { return voice.hangUp() }
        startVoiceCall(source: source)
    }

    func startVoiceCall(source: VoiceSound.Source = .microphone) {
        showCue()
        cue.turn(to: .talk)
        guard voice?.isLive != true else { return }
        if let block = voiceStartBlock { return say(block.message, tone: .failure) }
        do { try services.voice.startLocal(source: source) } catch { fail(error) }
    }
}
#endif
