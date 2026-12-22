import SwiftUI

/// 设置页顶上的 Cue：这一页唯一的主角。大头像放在页面底上（不垫圆底）、能改的名字、开关；名字下一句只在有话说时出现（没开成的原因、被挡住时等的是什么）。
/// 下面并排两项：通话声音（通不了话时标签后一颗琥珀点），与运行在哪台 Mac（开着、且有别的 Mac 可换时才有）。宽处头像占标题那一栏，名字与下面几组的行对齐。
struct CueHero: View {
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @Environment(\.settingsWide) private var wide
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var model = CueSettingsModel()

    var body: some View {
        let settings = model.settings ?? .empty
        #if os(macOS)
        let here: String? = services.hostID
        let hosts = settings.hosts(here: here)
        let noHost: String? = nil
        #else
        let here: String? = nil
        let hosts = settings.hosts(here: here)
        let noHost = hosts.isEmpty ? CueSettings.noHost(services) : nil
        #endif
        let blocked = settings.gate(services).waitingReason ?? noHost
        let note = model.failure ?? (model.isOn ? nil : blocked)
        let stacks = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.block)) : AnyLayout(HStackLayout(alignment: .top, spacing: Spacing.part))
        let properties = stacks {
            property(CueVoiceSetting.title, mark: CueVoiceSetting.block(services, voice: settings.profile.callVoice).map { VoiceBlockDot(issue: $0) }) {
                CueVoiceSetting(model: model)
            }
            if let running = settings.profile.activeHost, model.isOn, Self.canMove(from: running, among: hosts) {
                property(.verbatim(CueSettings.hostTitle), busy: model.enabling != nil) {
                    CueHostSetting(running: running, hosts: hosts, model: model)
                }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        VStack(alignment: .leading, spacing: Spacing.block) {
            HStack(alignment: .center, spacing: Spacing.block) {
                CueAvatar(beat, size: wide ? .heroLarge : .hero, plate: false)
                    .frame(width: wide ? SettingsLayout.titleColumn : nil, alignment: .leading)
                VStack(alignment: .leading, spacing: Spacing.group) {
                    VStack(alignment: .leading, spacing: Spacing.tight) {
                        HStack(spacing: Spacing.group) {
                            CueNameField(model: model)
                                .font(Typography.cueName)
                                .labelsHidden()
                            CueSwitch(model: model, here: here)
                                .disabled(!model.isOn && blocked != nil)
                        }
                        if let note {
                            Text(note).font(Typography.secondary)
                                .foregroundStyle(model.failure == nil ? palette.ink3 : palette.failure)
                                .fixedSize(horizontal: false, vertical: true)
                                .transition(.opacity)
                        }
                    }
                    if wide { properties }
                }
                .frame(maxWidth: SettingsLayout.rows, alignment: .leading)
            }
            if !wide { properties }
        }
        .cueSettings(model)
        .animation(Motion.fade, value: model.isOn)
        .animation(Motion.fade, value: note)
    }

    private func property(_ title: LocalizedStringResource, busy: Bool = false, mark: VoiceBlockDot? = nil,
                          @ViewBuilder _ control: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Spacing.hair) {
            HStack(spacing: Spacing.glyph) {
                Text(verbatim: String(localized: title)).font(Typography.meta).foregroundStyle(palette.ink3)
                if busy { Spinner(.mini) }
                mark
            }
            control().frame(minHeight: ControlSize.compact.height)
        }
        .accessibilityElement(children: .contain)
    }

    /// 有得选才出"在哪台 Mac 上运行"：除了正在跑的那台，还有别的可选的 Mac。只有一台时它是个只有一项的菜单。
    private static func canMove(from running: String, among hosts: [CueSettings.Host]) -> Bool {
        hosts.contains { $0.selectable && $0.id != running }
    }

    private var beat: CueBeat {
        if model.turning == true || model.enabling != nil { return .hearing }
        return model.isOn ? .resting : .away
    }
}
