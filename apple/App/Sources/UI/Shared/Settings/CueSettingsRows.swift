import SwiftUI

struct CueSettingsRows: View {
    @Environment(AppServices.self) private var services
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
        CueSwitchRow(model: model, here: here, blocked: settings.gate(services).waitingReason ?? noHost)
            .cueSettings(model)
        SettingRow(title: CueVoiceSetting.title, icon: Image(.voice)) { CueVoiceSetting(model: model) }
        if let running = settings.profile.activeHost, model.isOn {
            SettingRow(title: .verbatim(CueSettings.hostTitle), icon: Image(.mac), busy: model.enabling != nil) {
                CueHostSetting(running: running, hosts: hosts, model: model)
            }
            .transition(.opacity)
        }
    }
}
