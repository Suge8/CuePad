#if os(macOS)
import SwiftUI

struct UpdateRow: View {
    @Environment(AppServices.self) private var services

    var body: some View {
        @Bindable var updates = services.updates
        SettingRow(title: "自动更新") {
            Toggle("自动更新", isOn: $updates.automaticallyChecks).labelsHidden().toggleStyle(.brandSwitch).disabled(!updates.isAvailable)
        }
    }
}
#endif
