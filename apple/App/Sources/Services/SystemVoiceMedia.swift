#if os(iOS)
import Foundation

/// 手机这一端的系统语音，当一份 `VoiceMedia` 用：听写、朗读都在手机上，和 Mac 之间只来回字（`VoiceSpeech`）。
/// 准备（权限、语言包、开麦克风）都在 `offer` 里做，不成当场有原因；Mac 应了才把听到的往外报。
final class SystemVoiceMedia: VoiceMedia {
    private let voice: SystemVoice
    private var answered = false
    var onEvent: (VoiceSound.Event) -> Void = { _ in }
    var onSpeech: (VoiceSpeech) -> Void = { _ in }
    var version: UInt8 { VoiceSignalFormat.speechVersion }

    init(source: VoiceSound.Source) { voice = SystemVoice(source: source) }

    func offer() async throws -> String {
        try await voice.start { [weak self] event in
            guard let self else { return }
            switch event {
            case .sound(let sound): onEvent(sound)
            case .failed(let error):
                AppServices.log.error("System voice failed: \(String(describing: error), privacy: .public)")
                onEvent(.ended(.mediaFailed))
            case .began: report(.began)
            case .said(let text): report(.said(text: text))
            case .hushed: report(.hushed)
            case .reading(let reading): report(.reading(reading))
            }
        }
        return ""
    }

    private func report(_ speech: VoiceSpeech) { if answered { onSpeech(speech) } }

    func accept(answer: String) async throws {
        answered = true
        onEvent(.connected)
    }

    func ready(sounds: Bool) { voice.ready(sounds: sounds) }
    func say(_ text: String) { voice.say(text) }
    func setMuted(_ muted: Bool) async throws { voice.setMuted(muted) }
    func close() async { await voice.close() }
}
#endif
