import CloudKit
import CueStore
import CueSync
import OSLog
import Synchronization
import UserNotifications

/// 锁屏通知到达时取回触发它的记录（同一 iCloud 容器，加密字段在设备上解密），把通用句改写成具体内容。取不到（没网、超时、记录已删）就保持通用句。
/// 系统在任意线程调用 `didReceive` 与 `serviceExtensionTimeWillExpire`，取回记录的回调又在另一条线程：
/// 手里的内容与交付回调放在一把锁里，只交付一次。
@objc(NotificationService)
final class NotificationService: UNNotificationServiceExtension, @unchecked Sendable {
    /// 内容与回调是系统框架的非 Sendable 类型，只在锁里碰。
    private struct Pending: @unchecked Sendable {
        var content: UNMutableNotificationContent
        var deliver: (UNNotificationContent) -> Void
    }

    private static let container = AppIdentity.iCloudContainer
    private static let log = Logger(subsystem: AppIdentity.id, category: "notify")
    private let pending = Mutex<Pending?>(nil)

    override func didReceive(_ request: UNNotificationRequest, withContentHandler handler: @escaping (UNNotificationContent) -> Void) {
        let userInfo = request.content.userInfo
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent,
              let notification = CKNotification(fromRemoteNotificationDictionary: userInfo) as? CKQueryNotification,
              let recordID = notification.recordID
        else { return handler(request.content) }
        let database = CKContainer(identifier: Self.container).privateCloudDatabase
        let alert = CloudAlert(userInfo: userInfo)
        // 推送带的是系统默认音（订阅里写死，改它要重新部署）：按种类换成 App 包里的那一声，和 Mac 同一套；"音效"关着就不响
        if let alert {
            let sounds = UserDefaults(suiteName: AppIdentity.appGroup)?.object(forKey: AlertTone.enabledKey) as? Bool ?? true
            content.sound = sounds ? UNNotificationSound(named: UNNotificationSoundName(alert.kind.tone.rawValue + ".caf")) : nil
        }
        switch alert {
        case .cue:
            pending.withLock { $0 = Pending(content: content, deliver: handler) }
            let profile = CKRecord.ID(recordName: CueProfile.syncRecordName, zoneID: recordID.zoneID)
            database.fetch(withRecordIDs: [recordID, profile]) { result in
                let records = (try? result.get()) ?? [:]
                guard let message = try? records[recordID]?.get() else { return self.finish() }
                if let text = CueAlertText.content(message: message, profile: try? records[profile]?.get()) { self.apply(text) }
                self.finish()
            }
        case .session(let tap):
            content.threadIdentifier = tap.thread
            pending.withLock { $0 = Pending(content: content, deliver: handler) }
            let kind = tap.kind
            database.fetch(withRecordID: recordID) { record, _ in
                if let record, let text = AlertText.content(for: record, kind: kind) { self.apply(text) }
                self.finish()
            }
        case nil: handler(request.content)
        }
    }

    override func serviceExtensionTimeWillExpire() {
        finish()
    }

    private func apply(_ text: (title: String, body: String)) {
        Self.log.notice("改写通知：标题 \(text.title, privacy: .private)，正文 \(text.body, privacy: .private)")
        pending.withLock {
            $0?.content.title = text.title
            $0?.content.body = text.body
        }
    }

    private func finish() {
        guard let done = pending.withLock({ pending in defer { pending = nil }; return pending }) else { return }
        done.deliver(done.content)
    }
}
