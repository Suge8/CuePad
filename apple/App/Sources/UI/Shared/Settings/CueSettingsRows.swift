import SwiftUI

/// 设置页顶上的 Cue：这一页的主角。大头像放在页面底上（不垫圆底）、能改的名字、开关；名字下一句是它在哪台 Mac 上运行，
/// 没开成、被挡住时换成原因。宽处头像占标题那一列，名字与下面各组的行同一条左缘。
struct CueHero: View {
    let model: CueSettingsModel
    @Environment(AppServices.self) private var services
    @Environment(\.settingsTitlesAside) private var aside
    @Environment(\.palette) private var palette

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
        HStack(spacing: aside ? SettingsLayout.columnGap : Spacing.block) {
            CueAvatar(beat, size: aside ? .heroLarge : .hero, plate: false)
                .frame(width: aside ? SettingsLayout.titles : nil, alignment: .leading)
            VStack(alignment: .leading, spacing: Spacing.hair) {
                CueNameField(model: model)
                    .font(Typography.cueName)
                    .labelsHidden()
                if let note {
                    Text(note).font(Typography.secondary)
                        .foregroundStyle(model.failure == nil ? palette.ink3 : palette.failure)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                } else if let running = settings.profile.activeHost, model.isOn {
                    CueHostSetting(running: running, hosts: hosts, model: model).transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            CueSwitch(model: model, here: here)
                .disabled(!model.isOn && blocked != nil)
        }
        .animation(Motion.fade, value: model.isOn)
        .animation(Motion.fade, value: note)
    }

    private var beat: CueBeat {
        if model.turning == true || model.enabling != nil { return .hearing }
        return model.isOn ? .resting : .away
    }
}
