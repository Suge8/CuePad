#if os(macOS)
import SwiftUI

/// 允许手机遥控这台 Mac（`AppServices.setRemoteControl`，默认开）。关着时现状写在名字下面，手机上这台 Mac 也显示成不可遥控。
struct RemoteControlRow: View {
    @Environment(AppServices.self) private var services

    var body: some View {
        let on = services.settings.remoteControl
        SettingRow(title: "允许手机遥控", tone: on ? .calm : .notice, status: on ? nil : Dotted(String(localized: "手机与 iPad 只能看，不能让这台 Mac 做事"))) {
            Toggle("允许手机遥控", isOn: Binding(get: { on }, set: { services.setRemoteControl($0) })).labelsHidden()
        } help: {
            SettingBubble(title: "允许手机遥控") {
                Text(verbatim: String(localized: "开着时，登录同一个 Apple ID 的手机与 iPad 能让这台 Mac 开会话、发话、批准 Agent 的请求、执行斜杠命令，对 Cue 说话，看活预览、和 Cue 通话"))
                Text(verbatim: String(localized: "关掉后这些都在这台 Mac 上拒收，正连着的通话与活预览随即断开；同步照常，手机上照样看得到会话与进展"))
            }
        }
    }
}
#endif
