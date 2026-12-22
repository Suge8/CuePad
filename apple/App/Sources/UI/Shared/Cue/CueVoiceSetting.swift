import CueStore
import SwiftUI

struct CueVoiceSetting: View {
    let model: CueSettingsModel
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette

    static var title: LocalizedStringResource { "通话声音" }

    var body: some View {
        let settings = model.settings ?? .empty
        let mac = settings.callMac(services), current = settings.profile.callVoice(on: mac)
        let preview = services.voice.preview
        let label: LocalizedStringResource = preview.playing == nil ? "试听" : "停止试听"
        HStack(spacing: Spacing.tight) {
            Button(label, icon: preview.playing == nil ? .play : .stop) {
                if preview.playing == nil { play(current) } else { preview.stop() }
            }
            .labelStyle(.iconOnly)
            .foregroundStyle(palette.ink2)
            // 裸图标只有字那么大：点按区四周放宽到一档控件高，排版不动（与标签左对齐）
            .padding(Spacing.item).contentShape(.rect).padding(-Spacing.item)
            .buttonStyle(PressStyle(.inline))
            .disabled(!services.voice.canPreview)
            MenuButton(sections: [section([.system], nil, current), mac?.callsWithCodex == false ? Self.codexMissing : section(CueVoice.codex, Self.codex, current)],
                       accessibilityLabel: Self.title, value: String(localized: current.title)) {
                HStack(spacing: Spacing.tight) {
                    Text(current.title).lineLimit(1)
                    Chevron(.expand)
                }
                .foregroundStyle(palette.ink2)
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

    private static var codex: LocalizedStringResource { "Codex 实时语音" }
    private static var codexMissing: ChoiceMenu.Section {
        .init(title: codex, choices: [.init(title: "在 Mac 上装好 Codex、登录 ChatGPT 后可选", disabled: true) {}])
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
