import CueStore
import SwiftUI

/// 设置里的"打电话"：两种通话并排，差在哪直接写在上面；点哪种就换成哪种、当场念一段。走 Codex 时下面多一行挑音色。
/// 试听只在这一页看得见时放：离开设置、收起窗口、手机退到后台就停（Mac 的页离开后还留在树上，不会 disappear，看 `pageActive`）。
struct CallRows: View {
    let model: CueSettingsModel
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var phase
    @PageActive private var pageActive
    /// 换到系统语音听一下再换回来，还是原来那个音色
    @State private var lastCodex: CueVoice?

    var body: some View {
        let settings = model.settings ?? .empty
        let mac = settings.callMac(services), current = settings.profile.callVoice(on: mac)
        let codex = current == .system ? lastCodex ?? settings.profile.codexVoice : current
        let playing = services.voice.preview.playing
        let pair = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: Spacing.group)) : AnyLayout(HStackLayout(spacing: Spacing.group))
        VStack(alignment: .leading, spacing: Spacing.group) {
            Text("点回复框右边的 \(Image(.call)) 就能和 \(settings.profile.name) 直接说话")
                .font(Typography.secondary)
                .foregroundStyle(palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
            pair {
                CallChoice(
                    title: "Codex 实时语音", facts: ["自然人声，说完就接话", "声音直接发给 OpenAI"],
                    blocked: mac?.callsWithCodex == false ? "先在 Mac 上装好 Codex，登录 ChatGPT" : nil,
                    wave: [0.3, 0.55, 0.9, 0.5, 1, 0.65, 0.35, 0.8, 0.45, 0.25, 0.6, 0.35],
                    chosen: current != .system, playing: playing != nil && playing != .system
                ) { choose(codex, over: current) } preview: { toggle(codex) }
                CallChoice(
                    title: "系统语音", facts: ["苹果朗读，想几秒再答", "声音不出这台设备"],
                    wave: Array(repeating: 0.4, count: 12),
                    chosen: current == .system, playing: playing == .system
                ) { choose(.system, over: current) } preview: { toggle(.system) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: pageActive) { if !pageActive { services.voice.preview.stop() } }
        .onChange(of: phase) { if phase == .background { services.voice.preview.stop() } }
        .onDisappear { services.voice.preview.stop() }
        #if os(macOS)
        .task(id: mac?.callsWithCodex) { if mac?.callsWithCodex == false { await recheckCodex() } }
        #endif
        if current != .system {
            SettingRow(title: "音色") {
                MenuButton(sections: [voices(codex)], accessibilityLabel: "音色", value: codex.name) { SettingPick(value: codex.name) }
            }
        }
    }

    private func voices(_ current: CueVoice) -> ChoiceMenu.Section {
        ChoiceMenu.Section(choices: CueVoice.codex.map { voice in
            ChoiceMenu.Choice(title: .verbatim(voice.name), checked: voice == current) { choose(voice, over: current) }
        })
    }

    private func choose(_ voice: CueVoice, over current: CueVoice) {
        if current != .system { lastCodex = current }
        model.chooseVoice(voice, services)
        play(voice)
    }

    private func toggle(_ voice: CueVoice) {
        if services.voice.preview.playing == voice { services.voice.preview.stop() } else { play(voice) }
    }

    private func play(_ voice: CueVoice) {
        do { try services.voice.playPreview(voice) } catch { model.fail(error) }
    }

    #if os(macOS)
    /// 他可能刚去终端装好、登好：打开设置时查一遍，切回来再查，能用了那一张当场亮起
    private func recheckCodex() async {
        let returns = NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification)
        do {
            try await services.macAgents.record(redetecting: true)
            for await _ in returns { try await services.macAgents.record(redetecting: true) }
        } catch { if !Task.isCancelled { model.fail(error) } }
    }
    #endif
}

/// 一种通话：声音的样子、名字、两句差别，右上角试听。用不了时第二句换成缺什么，整张点不动。
private struct CallChoice: View {
    let title: LocalizedStringResource
    let facts: [LocalizedStringResource]
    var blocked: LocalizedStringResource?
    let wave: [CGFloat]
    let chosen: Bool
    let playing: Bool
    let choose: () -> Void
    let preview: () -> Void
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.block)
        Button(action: choose) {
            VStack(alignment: .leading, spacing: Spacing.item) {
                VoiceWave(bars: wave, playing: playing, color: chosen ? palette.signature : palette.ink3)
                Text(verbatim: String(localized: title)).font(Typography.secondaryBold).foregroundStyle(blocked == nil ? palette.ink : palette.ink3)
                VStack(alignment: .leading, spacing: Spacing.hair) {
                    if let blocked {
                        Text(verbatim: String(localized: blocked)).foregroundStyle(palette.waiting)
                    } else {
                        ForEach(facts, id: \.key) { Text(verbatim: String(localized: $0)) }
                    }
                }
                .font(Typography.meta)
                .foregroundStyle(palette.ink2)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(Spacing.group)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(chosen ? palette.signatureWash : palette.paper, in: shape)
            .overlay { shape.strokeBorder(chosen ? palette.ink : palette.hair, lineWidth: chosen ? 2 : 1) }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle(.card))
        .disabled(blocked != nil)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .overlay(alignment: .topTrailing) {
            Button(playing ? "停止试听" : "试听", icon: playing ? .stop : .play, action: preview)
                .labelStyle(.iconOnly)
                .buttonStyle(ControlButtonStyle(kind: .icon, size: .compact))
                .disabled(!services.voice.canPreview)
                .padding(Spacing.tight)
        }
    }
}

/// 一段声音的样子：Codex 高高低低，系统语音一般高。念着时跟着跳。
private struct VoiceWave: View {
    let bars: [CGFloat]
    let playing: Bool
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let height: CGFloat = 28, bar: CGFloat = 3, gap: CGFloat = 3

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !playing || reduceMotion)) { context in
            Canvas { canvas, size in
                let beat = context.date.timeIntervalSinceReferenceDate * 7
                for (index, level) in bars.enumerated() {
                    let lift = playing && !reduceMotion ? 0.45 + 0.75 * abs(sin(beat + Double(index) * 1.3)) : 1
                    let height = max(Self.bar, min(size.height, size.height * level * lift))
                    let frame = CGRect(x: CGFloat(index) * (Self.bar + Self.gap), y: (size.height - height) / 2, width: Self.bar, height: height)
                    canvas.fill(Path(roundedRect: frame, cornerRadius: Self.bar / 2), with: .color(color))
                }
            }
        }
        .frame(width: CGFloat(bars.count) * (Self.bar + Self.gap) - Self.gap, height: Self.height)
        .readerHidden(true)
    }
}
