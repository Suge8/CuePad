import CueStore
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// 三端同一组：上面一行是能不能收（Mac 是系统通知的权限，手机与 iPad 是锁屏推送开没开通：权限、向系统注册、向 iCloud 登记），
/// 下面两类提示各一个开关。Mac 的开关只管这台；手机与 iPad 的推送是 iCloud 的订阅、同一个账号共用，开关也共用（`CueStore.pushAlertsMuted`）。
/// 关着的那一类整条不到，App 开着时的横幅与声音也没有（`AppServices.reach`）。
struct NotificationRows: View {
    let alerts: AlertCenter
    @Environment(AppServices.self) private var services
    #if os(iOS)
    @Environment(Workspace.self) private var workspace
    @State private var muted: Set<AlertKind>?
    #endif

    static func shown(_ services: AppServices) -> Bool {
        #if os(macOS)
        true
        #else
        services.sync != nil || DebugHooks.pinnedAlerts != nil
        #endif
    }

    var body: some View {
        #if os(macOS)
        permission
        #else
        PushStatusRow(alerts: alerts)
        #endif
        alertRow("等你回答时", kind: .waitingForUser, note: "Agent 在等你回答，或 Cue 有急事")
        #if os(iOS)
            .observing(services.store, into: $muted, onError: workspace.fail) { try $0.pushAlertsMuted() }
        #endif
        alertRow("有新回复时", kind: .awaitsReply, note: "Agent 做完了、轮到你看；Cue 值班时只提示它留给你的")
    }

    private func alertRow(_ title: LocalizedStringResource, kind: AlertKind, note: LocalizedStringResource) -> some View {
        SettingRow(title: title) {
            Toggle(String(localized: title), isOn: isOn(kind)).labelsHidden()
        } help: {
            SettingBubble(title: title) {
                Text(verbatim: String(localized: note))
                #if os(iOS)
                Text(verbatim: String(localized: "App 开着时的横幅也归它管"))
                Text(verbatim: String(localized: "手机与 iPad 共用这个开关：推送经你的 iCloud 发来，同一个账号的一起收"))
                #endif
            }
        }
    }

    private func isOn(_ kind: AlertKind) -> Binding<Bool> {
        #if os(macOS)
        @Bindable var settings = services.settings
        return $settings.alerts[kind]
        #else
        Binding {
            !(muted ?? []).contains(kind)
        } set: { [store = services.store, workspace] on in
            muted = on ? muted?.subtracting([kind]) : muted?.union([kind])
            workspace.attempt { try await store.setPushAlerts(kind, on: on) }
        }
        #endif
    }

    #if os(macOS)
    @ViewBuilder private var permission: some View {
        switch alerts.authorization {
        case .notDetermined:
            SettingRow(title: "系统通知", tone: .notice, status: Dotted(String(localized: "还没开启"))) {
                Button("开启") { Task { await alerts.requestAuthorization() } }.settingAction()
            }
        case .denied:
            SettingRow(title: "系统通知", tone: .notice, status: Dotted(String(localized: "已关闭，收不到提示"))) {
                Button("打开系统设置", action: openSystemSettings).settingAction()
            }
        default:
            EmptyView()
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
    @Environment(Workspace.self) private var workspace
    @Environment(\.openURL) private var openURL

    var body: some View {
        let live = AlertStatus(
            authorization: alerts.authorization, registration: alerts.registration, subscription: services.syncing.state.alerts, cue: workspace.cue.name)
        let status = DebugHooks.pinnedAlerts ?? live
        let detail = status.detail.map { Dotted($0) }
        if let diagnostics = status.diagnostics {
            SettingRow(title: .verbatim(status.title), tone: status.tone, status: detail, titleIsState: true) {
                action(status.action)
            } help: {
                SettingBubble(title: "详情") {
                    Text(diagnostics).font(Typography.caption.monospaced()).alwaysSelectable()
                }
            }
        } else {
            SettingRow(title: .verbatim(status.title), tone: status.tone, status: detail, titleIsState: true) { action(status.action) }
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
