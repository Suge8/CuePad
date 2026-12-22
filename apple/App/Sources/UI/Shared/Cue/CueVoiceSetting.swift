import CueStore
import SwiftUI

struct CueVoiceSetting: View {
    let model: CueSettingsModel
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette

    static var title: LocalizedStringResource { "通话声音" }

    /// 通话通不了的原因：Mac 上已知 Codex 没装，或上一次通话因缺 Codex、没登录没通（`AppSettings.voiceBlock`）。
    /// 没登录要起 Codex 才问得到，不在打开设置时探测。
    static func block(_ services: AppServices, voice: CueVoice) -> VoiceIssue? {
        guard voice != .system else { return nil }
        #if os(macOS)
        if services.agents.status(.codex)?.presence == .notFound { return .codexNotInstalled }
        #endif
        return services.settings.voiceBlock?.issue
    }

    var body: some View {
        let current = (model.settings ?? .empty).profile.callVoice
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
            MenuButton(sections: [section([.system], nil, current), section(CueVoice.codex, "Codex 实时语音", current)],
                       accessibilityLabel: Self.title, value: String(localized: current.title)) {
                HStack(spacing: Spacing.tight) {
                    Text(current.title).lineLimit(1)
                    Chevron(.expand)
                }
                .foregroundStyle(palette.ink2)
            }
        }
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

/// 通话声音标签后：通不了话时出现，琥珀点连着原因（“请先在 Mac 上登录 Codex”），点它长出气泡写为什么要 Codex。
struct VoiceBlockDot: View {
    let issue: VoiceIssue
    @Environment(\.palette) private var palette
    @State private var shown = BubbleSwitch()

    var body: some View {
        Button { shown.toggle() } label: {
            HStack(spacing: Spacing.glyph) {
                StatusDot(color: palette.waiting)
                Text(issue.message).foregroundStyle(palette.ink2)
            }
            .font(Typography.meta)
            .padding(Spacing.item).contentShape(.rect)
        }
        .padding(-Spacing.item)
        .buttonStyle(PressStyle(.inline))
        .help(Text(issue.message))
        .accessibilityLabel(Text(issue.message))
        .bubble($shown) {
            SettingBubble(title: CueVoiceSetting.title, width: 280) {
                Text(verbatim: String(localized: issue.message))
                Text(verbatim: String(localized: "通话用的是 Codex（OpenAI）的实时语音：在 Mac 上装好 Codex，用 ChatGPT 账号登录，API Key 不行；不想用 Codex 就选系统语音"))
            }
        }
    }
}
