import CloudKit
import CueStore
import Foundation
import os

#if DEBUG
actor SimulatedCloud: SyncCloud {
  private var zone: [CKRecord.ID: (seq: Int, record: CKRecord)] = [:]
  private var tombstones: [CKRecord.ID: (seq: Int, recordType: String)] = [:]
  private var seq = 0
  /// 登着别的账号时，各账号私有库里的记录
  private var others: [String: (zone: [CKRecord.ID: (seq: Int, record: CKRecord)], tombstones: [CKRecord.ID: (seq: Int, recordType: String)])] = [:]
  private var zoneExists = true
  /// 区这一次建起时的序号：早于它的令牌是删掉的那个区给的。
  private var zoneBorn = 0
  private var diagnostics = SideZone()
  /// 每个账号一把，同真的：换账号自然换钥匙
  private var relaySecrets: [String: Data] = [:]
  private var account = "simulated"
  private var status: CKAccountStatus? = .available
  private(set) var accountChecks = 0
  private(set) var namesAsked = 0
  /// 这个账号私有库里的订阅（`AlertSubscriptions`），换账号清空
  private(set) var alertSubscriptions: [CKSubscription.ID: CKSubscription] = [:]
  /// 每次列订阅时，认账号已问到用户名几次：用例拿它看动订阅之前认没认账号
  private(set) var subscriptionsListed: [Int] = []
  private var accountDelay: Duration?
  func setAccountDelay(_ delay: Duration?) { accountDelay = delay }
  private var uploadsFail = false
  private var losesEraseReply = false
  private var fault: @Sendable (Request) -> Fault? = { _ in nil }
  private var pageSize = Int.max
  private(set) var saved: [String] = []
  private static let log = Logger(subsystem: AppIdentity.id, category: "sync")
  private let now: @Sendable () -> Date

  init(_ records: [CKRecord] = [], now: @escaping @Sendable () -> Date = Date.init) {
    self.now = now
    for record in records {
      seq += 1
      zone[record.recordID] = (seq, record.stamped(created: now(), tag: String(seq)))
    }
  }

  func put(_ record: CKRecord) {
    seq += 1
    zone[record.recordID] = (seq, record.stamped(created: zone[record.recordID]?.record.creationDate ?? now(), tag: String(seq)))
    tombstones[record.recordID] = nil
  }

  /// 乱序检验注入的故障：每个请求先问一次 `fault`。
  enum Request: Sendable {
    case upload([CKRecord.ID])
    case changes
    case subscriptions
  }

  enum Fault: Sendable {
    case offline
    /// 整个请求被服务器以这个错误拒绝。
    case refused(CKError)
    /// 服务器收下了，回复没到。
    case replyLost
    /// 这几条各以给的错误失败，其余照常。
    case failing([CKRecord.ID: CKError])
    /// 拉取的令牌往回退这么多步，已给过的变更再给一遍。
    case replay(Int)
    case tokenExpired
  }

  func inject(pageSize: Int, _ fault: @escaping @Sendable (Request) -> Fault?) {
    self.pageSize = pageSize
    self.fault = fault
  }

  static var offline: CKError { CKError(.networkUnavailable, userInfo: [NSUnderlyingErrorKey: URLError(.notConnectedToInternet)]) }

  func signIn(_ account: String) {
    others[self.account] = (zone, tombstones)
    self.account = account
    alertSubscriptions = [:]
    zoneExists = true
    (zone, tombstones) = others[account] ?? ([:], [:])
    diagnostics = SideZone()
  }

  func setAccount(_ status: CKAccountStatus?) { self.status = status }

  func setUploadsFail(_ fail: Bool) { uploadsFail = fail }
  func setLosesEraseReply(_ loses: Bool) { losesEraseReply = loses }

  func accountStatus() async -> CKAccountStatus {
    accountChecks += 1
    if let accountDelay { try? await Task.sleep(for: accountDelay) }
    guard let status else {
      try? await Task.sleep(for: .seconds(3600))
      return .couldNotDetermine
    }
    return status
  }
  func accountName() -> String {
    namesAsked += 1
    return account
  }
  func relaySecret() -> Data {
    let secret = relaySecrets[account] ?? Data((0..<RelaySecret.length).map { _ in .random(in: .min ... .max) })
    relaySecrets[account] = secret
    return secret
  }

  func changes(since token: Data?, keys: [String]) throws -> ZoneChangeBatch {
    var after = token.flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? zoneBorn
    let fault = self.fault(.changes)
    if case .offline = fault { throw Self.offline }
    if case .refused(let error) = fault { throw error }
    guard zoneExists else { throw CKError(.zoneNotFound) }
    if after < zoneBorn { throw CKError(.changeTokenExpired) }
    switch fault {
    case .tokenExpired where token != nil: throw CKError(.changeTokenExpired)
    case .replay(let steps): after = max(after - steps, zoneBorn)
    default: break
    }
    let changed = zone.filter { $0.value.seq > after }.map { (seq: $0.value.seq, id: $0.key, record: Optional($0.value.record.withoutFile), type: $0.value.record.recordType) }
    let gone = tombstones.filter { $0.value.seq > after }.map { (seq: $0.value.seq, id: $0.key, record: CKRecord?.none, type: $0.value.recordType) }
    let all = (changed + gone).sorted { $0.seq < $1.seq }
    let page = all.prefix(pageSize)
    let moreComing = all.count > page.count
    return ZoneChangeBatch(
      modifications: page.compactMap(\.record), deletions: page.filter { $0.record == nil }.map { ($0.id, $0.type) },
      token: Data(String(moreComing ? page.last?.seq ?? seq : seq).utf8), moreComing: moreComing)
  }

  func records(_ ids: [CKRecord.ID], keys: [String]) throws -> [CKRecord] {
    guard zoneExists else { throw CKError(.zoneNotFound) }
    return ids.compactMap { zone[$0]?.record.keeping(keys) }
  }

  /// 游标是上一页最后一个记录名。
  func records(of type: String, after cursor: Data?) throws -> RecordPage {
    guard zoneExists else { throw CKError(.zoneNotFound) }
    let after = cursor.map { String(decoding: $0, as: UTF8.self) } ?? ""
    let found = zone.values.map(\.record).filter { $0.recordType == type && $0.recordID.recordName > after }.sorted { $0.recordID.recordName < $1.recordID.recordName }
    let page = found.prefix(pageSize)
    return RecordPage(records: page.map(\.withoutFile), next: found.count > page.count ? page.last.map { Data($0.recordID.recordName.utf8) } : nil)
  }

  func uploadFile(_ record: CKRecord, progress: @Sendable (Double) -> Void) -> SentRecords {
    progress(1)
    return upload(saving: [record], deleting: [])
  }

  func resumedFileUploads() -> [ResumedUpload] { [] }

  func downloadFile(_ id: CKRecord.ID, progress: @Sendable (Double) -> Void) -> CKRecord? {
    progress(1)
    return zone[id]?.record
  }

  func upload(saving: [CKRecord], deleting: [CKRecord.ID]) -> SentRecords {
    let fault = uploadsFail ? .offline : self.fault(.upload(saving.map(\.recordID) + deleting))
    let all = saving.map(\.recordID) + deleting
    let failing: [CKRecord.ID: CKError] =
      switch fault {
      case .offline: Dictionary(all.map { ($0, Self.offline) }, uniquingKeysWith: { $1 })
      case .refused(let error): Dictionary(all.map { ($0, error) }, uniquingKeysWith: { $1 })
      case _ where !zoneExists: Dictionary(all.map { ($0, CKError(.zoneNotFound)) }, uniquingKeysWith: { $1 })
      case .failing(let errors): errors
      default: [:]
      }
    var sent = SentRecords()
    for record in saving {
      let server = zone[record.recordID]?.record
      if let error = failing[record.recordID] {
        sent.failedSaves.append((record, error))
      } else if let server, server.recordChangeTag != record.recordChangeTag {
        // 真的 CloudKit 在冲突错误里带不带创建时刻没核实过，按不带的来
        let theirs = server.withoutFile.stamped(created: nil, tag: server.recordChangeTag ?? "")
        sent.failedSaves.append((record, CKError(.serverRecordChanged, userInfo: [CKRecordChangedErrorServerRecordKey: theirs])))
      } else if server == nil, record.recordChangeTag != nil {
        // 带着版本号保存服务器上已删的记录：Apple 文档没写，CloudKit 回 unknownItem（11/2003，"recordChangeTag specified, but record not found"），2026-12-04 在开发环境核实。
        sent.failedSaves.append((record, CKError(.unknownItem)))
      } else {
        put(server.map { Self.changing($0, as: record) } ?? record)
        sent.saved.append(zone[record.recordID]?.record ?? record)
        saved.append(record.recordID.recordName)
      }
    }
    for id in deleting {
      if let error = failing[id] {
        sent.failedDeletes.append((id, error))
        continue
      }
      sent.deleted.append(id)
      guard let gone = zone.removeValue(forKey: id) else { continue }
      seq += 1
      tombstones[id] = (seq, gone.record.recordType)
    }
    Self.log.notice("替身 iCloud 收下 \(sent.saved.count, privacy: .public) 条、删除 \(sent.deleted.count, privacy: .public) 条")
    guard case .replyLost = fault else { return sent }
    let lost = CKError(.networkFailure, userInfo: [NSUnderlyingErrorKey: URLError(.networkConnectionLost)])
    return SentRecords(failedSaves: sent.saved.map { ($0, lost) } + sent.failedSaves, failedDeletes: sent.deleted.map { ($0, lost) } + sent.failedDeletes)
  }

  /// 存已有的记录只改上传里改过的键，没碰的照服务器上的留着（`ifServerRecordUnchanged` 同 `changedKeys`，只多比版本标签，
  /// WWDC14 Advanced CloudKit）：上传缺的列不清，要清得设为空。
  private static func changing(_ server: CKRecord, as upload: CKRecord) -> CKRecord {
    let merged = server.copy() as! CKRecord
    for key in upload.changedKeys() {
      if let value = upload.encryptedValues[key] {
        merged.encryptedValues[key] = value
      } else if let value = upload[key] {
        merged[key] = value
      } else if merged.encryptedValues[key] != nil {
        merged.encryptedValues[key] = nil
      } else {
        merged[key] = nil
      }
    }
    return merged
  }

  /// 用代码删掉同步区，同 CloudKit 开发环境里核实过的（2026-12-04）：之后存记录逐条回 zoneNotFound（删记录没测，按同样处理），拉变更整个回 zoneNotFound，按名取记录逐条回（`CloudDatabase.records` 当整个请求的错抛出）；
  /// 再建区后旧令牌回 changeTokenExpired，带旧版本号存回 unknownItem（由"服务器上没有"那条照常出）。
  /// 用户在 iCloud 设置里删数据时回的 userDeletedZone 没核实，不模拟。返回删区时还在服务器上的记录名。
  @discardableResult
  func deleteZone() -> Set<String> {
    zoneExists = false
    let names = Set(zone.keys.map(\.recordName))
    zone = [:]
    tombstones = [:]
    return names
  }

  func zones() throws -> [CKRecordZone.ID] {
    if uploadsFail { throw Self.offline }
    return [CloudSync.zoneID] + (relaySecrets[account] == nil ? [] : [RelaySecret.recordID.zoneID])
  }

  /// `losesEraseReply`：服务器照删，答复在路上丢了。
  func deleteZones(_ zones: [CKRecordZone.ID]) throws {
    deleteZone()
    diagnostics = SideZone()
    if zones.contains(RelaySecret.recordID.zoneID) { relaySecrets[account] = nil }
    if losesEraseReply { throw CKError(.serverResponseLost) }
  }

  func saveZone() {
    guard !zoneExists else { return }
    zoneExists = true
    seq += 1
    zoneBorn = seq
  }

  func diagnosticChanges(since token: Data?) throws -> ZoneChangeBatch {
    guard diagnostics.exists else { throw CKError(.zoneNotFound) }
    return diagnostics.changes(since: token)
  }

  func uploadDiagnostics(saving: [CKRecord], deleting: [CKRecord.ID]) -> SentRecords {
    guard !uploadsFail else { return SentRecords(failedSaves: saving.map { ($0, Self.offline) }, failedDeletes: deleting.map { ($0, Self.offline) }) }
    diagnostics.exists = true
    return diagnostics.upload(saving: saving, deleting: deleting)
  }

  private struct SideZone {
    var exists = false
    var records: [CKRecord.ID: (seq: Int, record: CKRecord)] = [:]
    var tombstones: [CKRecord.ID: (seq: Int, recordType: String)] = [:]
    var seq = 0

    func changes(since token: Data?) -> ZoneChangeBatch {
      let after = token.flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? 0
      let changed = records.values.filter { $0.seq > after }.sorted { $0.seq < $1.seq }.map(\.record)
      let gone = tombstones.filter { $0.value.seq > after }.sorted { $0.value.seq < $1.value.seq }.map { ($0.key, $0.value.recordType) }
      return ZoneChangeBatch(modifications: changed, deletions: gone, token: Data(String(seq).utf8), moreComing: false)
    }

    mutating func upload(saving: [CKRecord], deleting: [CKRecord.ID]) -> SentRecords {
      var sent = SentRecords()
      for record in saving {
        seq += 1
        records[record.recordID] = (seq, record)
        tombstones[record.recordID] = nil
        sent.saved.append(record)
      }
      for id in deleting {
        guard let gone = records.removeValue(forKey: id) else {
          sent.failedDeletes.append((id, CKError(.unknownItem)))
          continue
        }
        seq += 1
        tombstones[id] = (seq, gone.record.recordType)
        sent.deleted.append(id)
      }
      return sent
    }
  }

  func subscriptions() throws -> [CKSubscription.ID: CKSubscription] {
    if case .refused(let error) = fault(.subscriptions) { throw error }
    subscriptionsListed.append(namesAsked)
    return alertSubscriptions
  }
  func save(_ subscription: CKSubscription) { alertSubscriptions[subscription.subscriptionID] = subscription }
  func delete(_ id: CKSubscription.ID) { alertSubscriptions[id] = nil }
}

/// 用例的替身：只写自己改的那几个请求，其余照 `inner` 回。
protocol SimulatedCloudWrapper: SyncCloud {
  var inner: SimulatedCloud { get }
}

extension SimulatedCloudWrapper {
  func accountStatus() async throws -> CKAccountStatus { await inner.accountStatus() }
  func accountName() async throws -> String { await inner.accountName() }
  func relaySecret() async throws -> Data { await inner.relaySecret() }
  func changes(since token: Data?, keys: [String]) async throws -> ZoneChangeBatch { try await inner.changes(since: token, keys: keys) }
  func records(_ ids: [CKRecord.ID], keys: [String]) async throws -> [CKRecord] { try await inner.records(ids, keys: keys) }
  func records(of type: String, after cursor: Data?) async throws -> RecordPage { try await inner.records(of: type, after: cursor) }
  func upload(saving: [CKRecord], deleting: [CKRecord.ID]) async throws -> SentRecords { await inner.upload(saving: saving, deleting: deleting) }
  func uploadFile(_ record: CKRecord, progress: @escaping @Sendable (Double) -> Void) async throws -> SentRecords {
    await inner.uploadFile(record, progress: progress)
  }
  func resumedFileUploads() async throws -> [ResumedUpload] { await inner.resumedFileUploads() }
  func downloadFile(_ id: CKRecord.ID, progress: @escaping @Sendable (Double) -> Void) async throws -> CKRecord? {
    await inner.downloadFile(id, progress: progress)
  }
  func saveZone() async throws { await inner.saveZone() }
  func zones() async throws -> [CKRecordZone.ID] { try await inner.zones() }
  func deleteZones(_ zones: [CKRecordZone.ID]) async throws { try await inner.deleteZones(zones) }
  func diagnosticChanges(since token: Data?) async throws -> ZoneChangeBatch { try await inner.diagnosticChanges(since: token) }
  func uploadDiagnostics(saving: [CKRecord], deleting: [CKRecord.ID]) async throws -> SentRecords {
    await inner.uploadDiagnostics(saving: saving, deleting: deleting)
  }
  func subscriptions() async throws -> [CKSubscription.ID: CKSubscription] { try await inner.subscriptions() }
  func save(_ subscription: CKSubscription) async throws { await inner.save(subscription) }
  func delete(_ id: CKSubscription.ID) async throws { await inner.delete(id) }
}

extension CloudSync {
  public static func simulated(store: CueStore, peerFloor: Int) -> CloudSync {
    let floor = CKRecord(recordType: PeerFloor.recordType, recordID: PeerFloor(zoneID: zoneID).id)
    floor[PeerFloor.field] = peerFloor as NSNumber
    let cloud = SimulatedCloud([floor])
    return CloudSync(store: store) { cloud }
  }
}

struct UnreachableCloud: SyncCloud {
  private static let offline = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
  static var failure: CKError { CKError(.networkUnavailable, userInfo: [NSUnderlyingErrorKey: offline]) }

  func accountStatus() -> CKAccountStatus { .available }
  func accountName() -> String { "simulated" }
  func relaySecret() throws -> Data { throw Self.failure }
  func changes(since token: Data?, keys: [String]) throws -> ZoneChangeBatch { throw Self.failure }
  func records(_ ids: [CKRecord.ID], keys: [String]) throws -> [CKRecord] { throw Self.failure }
  func records(of type: String, after cursor: Data?) throws -> RecordPage { throw Self.failure }
  func upload(saving: [CKRecord], deleting: [CKRecord.ID]) throws -> SentRecords {
    let ids = saving.map(\.recordID) + deleting
    throw CKError(.partialFailure, userInfo: [CKPartialErrorsByItemIDKey: Dictionary(uniqueKeysWithValues: ids.map { ($0, Self.offline) })])
  }
  func uploadFile(_ record: CKRecord, progress: @Sendable (Double) -> Void) throws -> SentRecords { throw Self.failure }
  func resumedFileUploads() throws -> [ResumedUpload] { throw Self.failure }
  func downloadFile(_ id: CKRecord.ID, progress: @Sendable (Double) -> Void) throws -> CKRecord? { throw Self.failure }
  func saveZone() throws { throw Self.failure }
  func zones() throws -> [CKRecordZone.ID] { throw Self.failure }
  func deleteZones(_ zones: [CKRecordZone.ID]) throws { throw Self.failure }
  func diagnosticChanges(since token: Data?) throws -> ZoneChangeBatch { throw Self.failure }
  func uploadDiagnostics(saving: [CKRecord], deleting: [CKRecord.ID]) throws -> SentRecords { throw Self.failure }
  func subscriptions() throws -> [CKSubscription.ID: CKSubscription] { throw Self.failure }
  func save(_ subscription: CKSubscription) throws { throw Self.failure }
  func delete(_ id: CKSubscription.ID) throws { throw Self.failure }
}

extension CloudSync {
  public static func unreachable(store: CueStore) -> CloudSync { CloudSync(store: store) { UnreachableCloud() } }
}

extension CKRecord {
  /// 带着服务器收下时刻与版本号的一份：`creationDate` 与 `recordChangeTag` 没有公开的写法，整条归档后读回时换掉这两项。
  func stamped(created date: Date? = .now, tag: String = UUID().uuidString) -> CKRecord {
    let archiver = NSKeyedArchiver(requiringSecureCoding: true)
    encode(with: archiver)
    archiver.finishEncoding()
    guard let reader = try? ServerStamp(forReadingFrom: archiver.encodedData, date: date, tag: tag), let stamped = CKRecord(coder: reader) else { return self }
    return stamped
  }

  var fileBytes: Int? {
    guard let url = (self[RecordMapper.fileKey] as? CKAsset)?.fileURL else { return nil }
    return (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
  }

  /// 只带这几个字段的一份。
  func keeping(_ keys: [String]) -> CKRecord {
    guard let copy = copy() as? CKRecord else { return self }
    for key in Set(copy.allKeys() + copy.encryptedValues.allKeys()).subtracting(keys) {
      if copy.encryptedValues[key] != nil { copy.encryptedValues[key] = nil } else { copy[key] = nil }
    }
    return copy
  }

  var withoutFile: CKRecord {
    guard self[RecordMapper.fileKey] != nil, let copy = copy() as? CKRecord else { return self }
    copy[RecordMapper.fileKey] = nil
    return copy
  }
}

private final class ServerStamp: NSKeyedUnarchiver {
  private let date: Date?
  private let tag: String

  init(forReadingFrom data: Data, date: Date?, tag: String) throws {
    (self.date, self.tag) = (date, tag)
    try super.init(forReadingFrom: data)
    requiresSecureCoding = true
  }

  override func decodeObject(forKey key: String) -> Any? {
    switch key {
    case "RecordCtime": date
    case "ETag": tag
    default: super.decodeObject(forKey: key)
    }
  }
}
#endif
