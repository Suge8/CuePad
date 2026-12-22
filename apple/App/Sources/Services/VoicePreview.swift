import AVFoundation
import CueStore
import Observation
import os

@Observable final class VoicePreview: NSObject, AVAudioPlayerDelegate {
    private(set) var playing: CueVoice?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var speaker: (synthesizer: AVSpeechSynthesizer, finish: SpeechFinish)?

    func play(_ voice: CueVoice) throws {
        stop()
        #if os(iOS)
        try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try AVAudioSession.sharedInstance().setActive(true)
        #endif
        if voice == .system {
            let text = String(localized: "登录页的白屏修好了，三项检查都过了。要我现在合并吗？")
            let synthesizer = AVSpeechSynthesizer(), finish = SpeechFinish(), utterance = AVSpeechUtterance(string: text)
            utterance.voice = SpeechVoice.best(for: text)
            finish.finished = { [weak self] _ in if self?.speaker?.synthesizer === synthesizer { self?.finished() } }
            synthesizer.delegate = finish
            speaker = (synthesizer, finish)
            playing = voice
            return synthesizer.speak(utterance)
        }
        let player = try AVAudioPlayer(contentsOf: Self.sample(voice))
        player.delegate = self
        player.play()
        self.player = player
        playing = voice
    }

    func stop() {
        player?.stop()
        speaker?.synthesizer.stopSpeaking(at: .immediate)
        finished()
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor in if let player = self.player, ObjectIdentifier(player) == id { self.finished() } }
    }

    private func finished() {
        guard playing != nil else { return }
        player = nil
        speaker = nil
        playing = nil
        #if os(iOS)
        do { try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        catch { Logger(subsystem: AppIdentity.id, category: "voice").error("Preview audio session not deactivated: \(error.localizedDescription, privacy: .public)") }
        #endif
    }

    private static func sample(_ voice: CueVoice) -> URL {
        let language = AppLanguage.isChinese ? "zh" : "en"
        return Bundle.main.url(forResource: "\(voice.rawValue)-\(language)", withExtension: "m4a")!
    }
}
