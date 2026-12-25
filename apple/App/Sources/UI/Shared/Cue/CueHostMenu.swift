import SwiftUI

struct CueHostMenu<Label: View>: View {
    let hosts: [CueSettings.Host]
    let use: Use
    let accessibilityLabel: String
    @ViewBuilder let label: () -> Label

    enum Use {
        case enable((CueSettings.Host) -> Void)
        case setting(running: String, change: (CueSettings.Host) -> Void)
    }

    var body: some View {
        MenuButton(sections: sections, accessibilityLabel: .verbatim(accessibilityLabel), value: value, label: label)
    }

    private var sections: [ChoiceMenu.Section] {
        switch use {
        case .enable(let pick):
            return [machines(checked: { _ in nil }, pick: pick)]
        case .setting(let running, let change):
            return [machines(checked: { $0.id == running }) { if $0.id != running { change($0) } }]
        }
    }

    private func machines(checked: (CueSettings.Host) -> Bool?, pick: @escaping (CueSettings.Host) -> Void) -> ChoiceMenu.Section {
        ChoiceMenu.Section(choices: hosts.map { host in
            ChoiceMenu.Choice(
                title: .verbatim(host.name), subtitle: host.note.isEmpty ? nil : .verbatim(host.note), image: .icon(.mac), checked: checked(host), disabled: !host.selectable
            ) { pick(host) }
        })
    }

    private var value: String? {
        guard case .setting(let running, _) = use else { return nil }
        return CueSettings.shown(running, in: hosts)
    }
}

/// Cue 名字下的那句：在哪台 Mac 上运行。有别的 Mac 可换时点它换。
struct CueHostSetting: View {
    let running: String
    let hosts: [CueSettings.Host]
    let model: CueSettingsModel
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette

    var body: some View {
        let name = CueSettings.shown(running, in: hosts)
        let line = Text("在「\(name)」上运行").font(Typography.secondary).foregroundStyle(palette.ink2)
        if hosts.contains(where: { $0.selectable && $0.id != running }) {
            CueHostMenu(hosts: hosts, use: .setting(running: running) { model.choose($0, services) }, accessibilityLabel: String(localized: "运行在")) {
                HStack(spacing: Spacing.tight) {
                    line
                    if model.enabling != nil { Spinner(.mini) } else { Chevron(.expand) }
                }
                .contentShape(.rect)
            }
            .disabled(model.enabling != nil)
        } else {
            line
        }
    }
}
