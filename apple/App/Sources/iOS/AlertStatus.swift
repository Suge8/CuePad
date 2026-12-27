#if os(iOS)
import CueSync
import Foundation
import UserNotifications

struct AlertStatus: Equatable {
    enum Action { case allow, openSettings, retry }

    let tone: StatusTone
    let title: String
    let detail: String?
    let diagnostics: String?
    let action: Action?

    init(authorization: UNAuthorizationStatus, registration: AlertCenter.Registration, subscription: AlertSubscriptionStatus, cue: String) {
        switch (authorization, registration, subscription) {
        case (.denied, _, _):
            self = Self(.notice, "通知已关闭", "有事等你时，锁屏不会提示", action: .openSettings)
        case (.notDetermined, _, _):
            self = Self(.notice, "未开启通知", "开启后，有事等你时锁屏会提示", action: .allow)
        case (_, .failed(let reason), _):
            self = Self(.failure, "锁屏通知注册失败", Self.retrying, diagnostics: reason, action: .retry)
        case (_, _, .failed(let reason)):
            self = Self(.failure, "锁屏通知登记失败", Self.retrying, diagnostics: reason, action: .retry)
        case (_, _, .offline):
            self = Self(.calm, "等待连接 iCloud", "没有网络或 iCloud 暂时不可用，连接后自动开启")
        case (_, .registered, .active):
            self = Self(.calm, "已开启锁屏通知", nil)
        default:
            self = Self(.calm, "正在开启…", nil)
        }
    }

    private static let retrying: LocalizedStringResource = "会自动重试，也可以现在重试"

    private init(_ tone: StatusTone, _ title: LocalizedStringResource, _ detail: LocalizedStringResource?, diagnostics: String? = nil, action: Action? = nil) {
        self.tone = tone
        self.title = String(localized: title)
        self.detail = detail.map { String(localized: $0) }
        self.diagnostics = diagnostics
        self.action = action
    }
}
#endif
