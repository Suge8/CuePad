import CueStore
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Mac 上是系统通知的权限与两类提示的开关；手机与 iPad 上是锁屏推送开没开通（权限、向系统注册、向 iCloud 登记）。
struct NotificationRows: View {
    let alerts: AlertCenter
    @Environment(AppServices.self) private var services

    static func shown(_ services: AppServices) -> Bool {
        #if os(macOS)
        true
        #else
        services.sync != nil || DebugHooks.args.pinnedAlerts != nil
        #endif
    }

    var body: some View {
        #if os(macOS)
        permission
        alertRow("等你", kind: .waitingForUser, note: "Agent 在等你回答，或 Cue 有急事")
        alertRow("有新回复", kind: .awaitsReply, note: "Agent 做完了、轮到你看；Cue 值班时只提示它留给你的")
        #else
        PushStatusRow(alerts: alerts)
        #endif
    }

    #if os(macOS)
    @ViewBuilder private var permission: some View {
        switch alerts.authorization {
        case .notDetermined:
            SettingRow(title: "系统通知", icon: Image(.alertsPending), tone: .notice, status: Dotted(String(localized: "还没开启"))) {
                Button("开启") { Task { await alerts.requestAuthorization() } }.settingAction()
            }
        case .denied:
            SettingRow(title: "系统通知", icon: Image(.alertsOff), tone: .notice, status: Dotted(String(localized: "已关闭，收不到提示"))) {
                Button("打开系统设置", action: openSystemSettings).settingAction()
            }
        default:
            EmptyView()
        }
    }

    private func alertRow(_ title: LocalizedStringResource, kind: AlertKind, note: LocalizedStringResource) -> some View {
        @Bindable var settings = services.settings
        return SettingRow(title: title, icon: Image(SessionShown(status: SessionAlert.status(kind)).icon)) {
            Toggle(String(localized: title), isOn: $settings.alerts[kind]).labelsHidden().toggleStyle(.switch)
        } help: {
            SettingBubble(title: title) { Text(note) }
        }
    }

    private func openSystemSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(AppIdentity.id)")!)
    }
    #endif
}

#if os(iOS)
private struct PushStatusRow: View {
    let alerts: AlertCenter
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL

    var body: some View {
        let live = AlertStatus(
            authorization: alerts.authorization, registration: alerts.registration, subscription: services.syncing.state.alerts)
        let status = DebugHooks.args.pinnedAlerts ?? live
        let tone: StatusTone = status.state == .problem ? .failure : .calm
        let icon = Image(status.state == .on ? .alertsOn : status.state == .pending ? .alertsPending : .alertsOff)
        let detail = status.detail.map { Dotted($0) }
        if let diagnostics = status.diagnostics {
            SettingRow(title: .verbatim(status.title), icon: icon, tone: tone, status: detail) {
                action(status.action)
            } help: {
                SettingBubble(title: "详情") {
                    Text(diagnostics).font(Typography.caption.monospaced()).textSelection(.enabled)
                }
            }
        } else {
            SettingRow(title: .verbatim(status.title), icon: icon, tone: tone, status: detail) { action(status.action) }
        }
    }

    @ViewBuilder private func action(_ action: AlertStatus.Action?) -> some View {
        switch action {
        case .retry:
            Button("重试") {
                alerts.retryRegistration()
                Task { await services.syncing.syncNow() }
            }
            .settingAction()
        case .openSettings:
            Button("打开系统通知设置") {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
            }
            .settingAction()
        case .allow:
            Button("开启通知") { Task { await alerts.requestAuthorization() } }.settingAction()
        case nil:
            EmptyView()
        }
    }
}
#endif
