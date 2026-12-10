#if os(macOS)
import AppKit
import ServiceManagement
import SwiftUI

/// 登录时打开（`LoginItem`）：定时与 Cue 值班都要 CuePad 开着。不碰真实世界时设置里不放这一行。
/// 开关按系统记下的样子：系统设置里还没批准时开关是开的；回到 CuePad 时重读一次（在系统设置里改过，或"移除装的东西"刚删了它）。
struct LoginItemRow: View {
    @State private var status = LoginItem.status
    @State private var failure: String?

    var body: some View {
        let pending = status == .requiresApproval
        SettingRow(
            title: "登录时打开", tone: failure != nil ? .failure : pending ? .notice : .calm,
            status: (failure ?? (pending ? String(localized: "等你在系统设置里允许") : nil)).map { Dotted($0) }) {
            if pending { Button("打开系统设置") { SMAppService.openSystemSettingsLoginItems() }.settingAction() }
            Toggle("登录时打开", isOn: Binding(get: { status == .enabled || pending }, set: set)).labelsHidden()
        } help: {
            SettingBubble(title: "登录时打开") { Text("定时与 Cue 值班都要 CuePad 开着") }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in status = LoginItem.status }
        .onReceive(NotificationCenter.default.publisher(for: LoginItem.changed)) { _ in status = LoginItem.status }
    }

    private func set(_ on: Bool) {
        do {
            try LoginItem.set(on)
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
        status = LoginItem.status
    }
}
#endif
