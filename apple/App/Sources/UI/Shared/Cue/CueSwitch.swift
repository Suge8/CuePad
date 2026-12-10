import CueStore
import SwiftUI

struct CueSwitch: View {
    let model: CueSettingsModel
    let here: String?
    @Environment(AppServices.self) private var services

    var body: some View {
        let name = (model.settings ?? .empty).profile.name
        Toggle(isOn: Binding(get: { model.isOn }, set: { model.turn($0, here: here, services) })) {
            Text("启用 \(name)")
        }
        .labelsHidden()
        .toggleStyle(.brandSwitch)
    }
}
