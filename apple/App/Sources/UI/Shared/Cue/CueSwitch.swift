import CueStore
import SwiftUI

struct CueSwitch: View {
    let model: CueSettingsModel
    let here: String?
    @Environment(AppServices.self) private var services
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let name = (model.settings ?? .empty).profile.name
        Toggle(isOn: Binding(get: { model.isOn }, set: turn)) {
            Text("启用 \(name)")
        }
        .labelsHidden()
    }

    private func turn(_ on: Bool) {
        #if os(macOS)
        if on, workspace.setsUpFirst((model.settings ?? .empty).resumeHost(here: here)) { return }
        #endif
        model.turn(on, here: here, services)
    }
}
