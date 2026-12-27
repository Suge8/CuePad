#if os(macOS)
import SwiftUI

/// 允许手机遥控这台 Mac（`AppServices.setRemoteControl`，默认开）。关着时现状写在名字下面，手机上这台 Mac 也显示成不可遥控。
struct RemoteControlRow: View {
    @Environment(AppServices.self) private var services

    var body: some View {
        let on = services.settings.remoteControl
        SettingRow(title: "允许我的手机遥控", tone: on ? .calm : .notice, status: on ? nil : Dotted(String(localized: "手机与 iPad 只能查看"))) {
            Toggle("允许我的手机遥控", isOn: Binding(get: { on }, set: { services.setRemoteControl($0) })).labelsHidden()
        }
    }
}
#endif
