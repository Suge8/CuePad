import CloudKit
import CueStore
import CueText
import Foundation

public struct AlertTap: Equatable, Sendable {
  public var kind: AlertKind
  public var sessionState: UUID

  public init(kind: AlertKind, sessionState: UUID) {
    self.kind = kind
    self.sessionState = sessionState
  }

  public var thread: String { sessionState.uuidString.lowercased() }
}

public enum CloudAlert: Equatable, Sendable {
  case session(AlertTap)
  case cue(message: UUID)

  public var kind: AlertKind {
    switch self {
    case .session(let tap): tap.kind
    case .cue: .waitingForUser
    }
  }

  public init?(userInfo: [AnyHashable: Any]) {
    guard let notification = CKNotification(fromRemoteNotificationDictionary: userInfo) as? CKQueryNotification,
      let name = notification.recordID?.recordName, let id = UUID(uuidString: name)
    else { return nil }
    switch notification.subscriptionID {
    case AlertSubscriptions.waitingID: self = .session(AlertTap(kind: .waitingForUser, sessionState: id))
    case AlertSubscriptions.settledID: self = .session(AlertTap(kind: .settled, sessionState: id))
    case AlertSubscriptions.replyID: self = .session(AlertTap(kind: .awaitsReply, sessionState: id))
    case AlertSubscriptions.cueID: self = .cue(message: id)
    default: return nil
    }
  }
}

public enum AlertText {
  public static func content(for record: CKRecord, kind: AlertKind) -> (title: String, body: String)? {
    let fields = record.encryptedValues, state = Open<WorkState>(rawValue: record["state"] as? String ?? "")
    guard let title = (fields["title"] as? String).flatMap({ $0.isEmpty ? nil : $0 }) else { return nil }
    let detail = fields["detail"] as? String
    let answered = (record["turnStartedAt"] as? Int64).flatMap { started in (record["answeredAt"] as? Int64).map { $0 >= started } } ?? false
    let awaited = AwaitedLine(
      state: state, question: (fields["question"] as? String).flatMap(Question.init(stored:)), detail: detail,
      reply: answered ? fields["lastReply"] as? String : nil)
    let failure = state == .known(.error) ? detail.flatMap(MarkdownBlock.opening) : nil
    return content(title: title, body: failure ?? awaited?.notice, kind: kind, status: SessionShown(state: state, fault: (fields["fault"] as? String).flatMap(Fault.init(stored:))).status)
  }

  /// `status` 是会话此刻的样子（`SessionShown`）：留给你的不都是答完了，被打断、出错的照实说。`body` 是出错的原因或要你定的那句（`AwaitedLine`）。
  public static func content(title: String, body: String?, kind: AlertKind, status: SessionShown.Status) -> (title: String, body: String) {
    switch (kind, status) {
    // 断在源头的几条只报一次，说的是要他做的那件事
    case (_, .halted(let fault, _)): (fault.request, String(localized: "\(title) 停在这里"))
    case (.waitingForUser, _): (String(localized: "\(title) 等你回答"), body ?? String(localized: "点按查看问题"))
    case (_, .interrupted): (String(localized: "\(title) 已中断"), String(localized: "点按查看进展"))
    case (_, .failed): (String(localized: "\(title) 出错了"), body ?? String(localized: "点按查看原因"))
    case (.awaitsReply, _), (.settled, _): (String(localized: "\(title) 新回复"), body ?? String(localized: "点按查看回复"))
    }
  }
}

public enum CueAlertText {
  public static func content(message: CKRecord, profile: CKRecord?) -> (title: String, body: String)? {
    func decoded<T: Decodable>(_ key: String, as type: T.Type) -> T? {
      (message.encryptedValues[key] as? String).flatMap { try? JSONDecoder().decode(type, from: Data($0.utf8)) }
    }
    guard let text = decoded("shownText", as: ShownText.self)?.text ?? message.encryptedValues["text"] as? String else { return nil }
    return CueAlert.content(name: profile?.encryptedValues["name"] as? String, text: text)
  }
}

protocol SubscriptionStore: Sendable {
  func subscriptions() async throws -> [CKSubscription.ID: CKSubscription]
  func save(_ subscription: CKSubscription) async throws
  func delete(_ id: CKSubscription.ID) async throws
}

/// 不订阅整个同步区的变化：Mac 每小时写三百次上下（会话细节、在线续期、预览），每次一条静默推送，远超系统每小时两三条的预算，
/// 被合并、节流后要紧的也跟着晚到。
/// 通知文案只用本地化 key 的通用句：标题与详情是加密字段，不可能出现在通知里；也不设 `desiredKeys`。删除不通知。
/// 谓词按标志而不是按状态，因为"同一状态下的重复更新"与"从工作中进入完成"这类转换在谓词里表达不了；标志只在转换那一次写入上置位（见 `StateRecorder`）。
/// 标志是一次性事件，通知反映服务端收到记录那一刻的状态：上传前会被同状态的更新沿用；状态已前进或会话已结束时未上传的标志作废、不送出（见 `StateRecorder`）。
/// 要保证每个事件都送达得另建追加式的通知事件记录，那是另一种设计，没有采用。
/// 谓词用到的明文字段由谓词本身推出（`queriedColumns`），生成的数据结构据此建可查询索引；加密字段服务端看不见，不能出现在谓词里。
/// 查询订阅是 schema 的一部分：改定义（谓词、选项、通知文案 key）要重新部署到生产，见 apple/CloudKit/AGENTS.md。
struct AlertSubscriptions {
  static let flagField = "notify"
  static let prefix = "cuepad."
  static let waitingID = prefix + "pi.waiting"
  static let settledID = prefix + "pi.settled"
  static let replyID = prefix + "pi.reply"
  static let sessionWakeID = prefix + "pi.wake"
  static let cueID = prefix + "cue"
  static let cueSaidID = prefix + "cue.said"
  static let resultID = prefix + "delivery.result"
  private static let waitingKey = "pi_alert_waiting", settledKey = "pi_alert_settled", replyKey = "pi_alert_reply", cueKey = "cue_alert"

  let zoneID: CKRecordZone.ID

  static let queriedColumns: [Table: Set<String>] = AlertSubscriptions(zoneID: CloudSync.zoneID).desired().reduce(into: [:]) { columns, subscription in
    guard let table = subscription.recordType.flatMap(Table.init(rawValue:)), let field = (subscription.predicate as? NSComparisonPredicate)?.leftExpression.keyPath
    else { preconditionFailure("订阅谓词只用一个字段的比较：\(subscription.predicate)") }
    columns[table, default: []].insert(field)
  }

  /// `muted`：手机与 iPad 关掉的那几类（`CueStore.pushAlertsMuted`）。同 Mac 的两个开关：等你回答（连 Cue 的急事）、有新回复（做完了、留给你的）。
  func desired(muted: Set<AlertKind> = []) -> [CKQuerySubscription] {
    let off = Set(muted.map(\.toggle)), waiting = !off.contains(AlertKind.waitingForUser.toggle), replies = !off.contains(AlertKind.awaitsReply.toggle)
    return [
      waiting ? alert(.piSessionStates, id: Self.waitingID, flag: AlertPush.alert(.waitingForUser).rawValue, key: Self.waitingKey) : nil,
      replies ? alert(.piSessionStates, id: Self.settledID, flag: AlertPush.alert(.settled).rawValue, key: Self.settledKey) : nil,
      replies ? alert(.piSessionStates, id: Self.replyID, flag: AlertPush.alert(.awaitsReply).rawValue, key: Self.replyKey) : nil,
      silent(.piSessionStates, id: Self.sessionWakeID, Self.flagged(AlertPush.wake.rawValue), on: [.firesOnRecordCreation, .firesOnRecordUpdate]),
      waiting ? alert(.cueMessages, id: Self.cueID, flag: CuePush.alert.rawValue, key: Self.cueKey) : nil,
      silent(.cueMessages, id: Self.cueSaidID, Self.flagged(CuePush.wake.rawValue), on: .firesOnRecordCreation),
      silent(
        .deliveryRequests, id: Self.resultID, NSPredicate(format: "status IN %@", [DeliveryStatus.succeeded.rawValue, DeliveryStatus.failed.rawValue]),
        on: [.firesOnRecordCreation, .firesOnRecordUpdate]),
    ].compactMap { $0 }
  }

  func ensure(in store: any SubscriptionStore, muted: Set<AlertKind> = []) async -> [(id: String?, error: any Error)] {
    let existing: [CKSubscription.ID: CKSubscription]
    do { existing = try await store.subscriptions() } catch { return [(nil, error)] }
    let wanted = desired(muted: muted)
    let wantedIDs = Set(wanted.map(\.subscriptionID))
    return await withTaskGroup(of: (String?, any Error)?.self) { group in
      for id in existing.keys where !wantedIDs.contains(id) && id.hasPrefix(Self.prefix) {
        group.addTask { await Self.attempt(id) { try await store.delete(id) } }
      }
      for subscription in wanted where !Self.matches(existing[subscription.subscriptionID], subscription) {
        group.addTask { await Self.attempt(subscription.subscriptionID) { try await store.save(subscription) } }
      }
      return await group.reduce(into: []) { failures, failure in if let failure { failures.append(failure) } }
    }
  }

  static func status(_ failures: [(id: String?, error: any Error)]) -> AlertSubscriptionStatus {
    guard !failures.isEmpty else { return .active }
    guard !failures.allSatisfy({ SyncFault($0.error).isOffline }) else { return .offline }
    return .failed(failures.map { [$0.id, $0.error.diagnosis].compactMap { $0 }.joined(separator: "：") }.sorted().joined(separator: "\n"))
  }

  private static func attempt(_ id: String, _ change: () async throws -> Void) async -> (String?, any Error)? {
    do {
      try await change()
      return nil
    } catch {
      return (id, error)
    }
  }

  private func alert(_ table: Table, id: String, flag: String, key: String) -> CKQuerySubscription {
    let subscription = query(table, id: id, Self.flagged(flag), on: [.firesOnRecordCreation, .firesOnRecordUpdate])
    let info = CKSubscription.NotificationInfo()
    info.alertLocalizationKey = key
    info.soundName = "default"
    info.shouldSendMutableContent = true
    info.shouldSendContentAvailable = true
    subscription.notificationInfo = info
    return subscription
  }

  private static func flagged(_ flag: String) -> NSPredicate { NSPredicate(format: "%K == %@", flagField, flag) }

  private func silent(_ table: Table, id: String, _ predicate: NSPredicate, on options: CKQuerySubscription.Options) -> CKQuerySubscription {
    let subscription = query(table, id: id, predicate, on: options)
    let info = CKSubscription.NotificationInfo()
    info.shouldSendContentAvailable = true
    subscription.notificationInfo = info
    return subscription
  }

  private func query(_ table: Table, id: String, _ predicate: NSPredicate, on options: CKQuerySubscription.Options) -> CKQuerySubscription {
    let subscription = CKQuerySubscription(recordType: table.rawValue, predicate: predicate, subscriptionID: id, options: options)
    subscription.zoneID = zoneID
    return subscription
  }

  private static func matches(_ existing: CKSubscription?, _ wanted: CKQuerySubscription) -> Bool {
    guard let existing = existing as? CKQuerySubscription else { return false }
    return existing.recordType == wanted.recordType && existing.predicate.predicateFormat == wanted.predicate.predicateFormat
      && existing.zoneID == wanted.zoneID && existing.querySubscriptionOptions == wanted.querySubscriptionOptions
      && existing.notificationInfo?.alertLocalizationKey == wanted.notificationInfo?.alertLocalizationKey
      && existing.notificationInfo?.shouldSendContentAvailable == wanted.notificationInfo?.shouldSendContentAvailable
      && existing.notificationInfo?.shouldSendMutableContent == wanted.notificationInfo?.shouldSendMutableContent
  }
}
