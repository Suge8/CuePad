import CueStore
import SwiftUI

struct CueVoiceSetting: View {
    let model: CueSettingsModel
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette

    private static var title: LocalizedStringResource { "通话声音" }

    var body: some View {
        let settings = model.settings ?? .empty
        let mac = settings.callMac(services), current = settings.profile.callVoice(on: mac)
        let name = String(localized: current.title)
        SettingRow(title: Self.title) {
            HStack(spacing: Spacing.tight) {
                preview(current)
                if mac?.callsWithCodex == false {
                    Text(verbatim: name).font(Typography.meta).foregroundStyle(palette.ink2)
                } else {
                    MenuButton(sections: [section([.system], nil, current), section(CueVoice.codex, "Codex 实时语音", current)], accessibilityLabel: Self.title, value: name) {
                        SettingPick(value: name)
                    }
                }
            }
        } help: {
            SettingBubble(title: Self.title) {
                Text(verbatim: String(localized: "系统语音用苹果的听写和朗读，不需要 Codex"))
                Text(verbatim: String(localized: "Codex 实时语音要先在 Mac 上装好 Codex，并登录 ChatGPT"))
            }
        }
        #if os(macOS)
        .task(id: mac?.callsWithCodex) { if mac?.callsWithCodex == false { await recheckCodex() } }
        #endif
    }

    #if os(macOS)
    /// 他可能刚去终端装好、登好：打开设置时查一遍，切回来再查，能用了选项当场亮起
    private func recheckCodex() async {
        let returns = NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification)
        do {
            try await services.macAgents.record(redetecting: true)
            for await _ in returns { try await services.macAgents.record(redetecting: true) }
        } catch { if !Task.isCancelled { model.fail(error) } }
    }
    #endif

    private func preview(_ voice: CueVoice) -> some View {
        let playing = services.voice.preview.playing != nil
        let label: LocalizedStringResource = playing ? "停止试听" : "试听"
        return Button(label, icon: playing ? .stop : .play) {
            if playing { services.voice.preview.stop() } else { play(voice) }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(ControlButtonStyle(kind: .icon, size: .compact))
        .disabled(!services.voice.canPreview)
    }

    private func section(_ voices: [CueVoice], _ title: LocalizedStringResource?, _ current: CueVoice) -> ChoiceMenu.Section {
        ChoiceMenu.Section(title: title, choices: voices.map { voice in
            ChoiceMenu.Choice(title: voice.title, checked: voice == current) {
                model.chooseVoice(voice, services)
                play(voice)
            }
        })
    }

    private func play(_ voice: CueVoice) {
        do { try services.voice.playPreview(voice) } catch { model.fail(error) }
    }
}

private extension CueVoice {
    var title: LocalizedStringResource { self == .system ? "系统语音" : .verbatim(name) }
}
