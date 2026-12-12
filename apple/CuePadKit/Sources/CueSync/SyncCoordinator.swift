import CloudKit
import CryptoKit
import CueStore
import Foundation
import os

actor SyncCoordinator {
  static let issueLimit = 50
  static let log = Logger(subsystem: AppIdentity.id, category: "delivery")
  static let syncLog = Logger(subsystem: AppIdentity.id, category: "sync")
  static let accountKey = "account"
  static let zoneBirthKey = "zoneBirth"
  static let pulledFieldsKey = "pulledFields"
  static let refetchedKey = "refetchedThrough"
  static let unappliedKey = "unapplied"
  static let syncedFields = Table.synced.flatMap { table in table.syncedFields.map { "\(table.rawValue).\($0.name)" } }.sorted()
  static func encode(_ fields: [String]) -> Data { Data(fields.joined(separator: "\n").utf8) }

  let store: CueStore
  nonisolated let zoneID: CKRecordZone.ID
  private let states = Broadcast(latest: Facts().state(accountUnconfirmed: false))
  private var published = Facts().state(accountUnconfirmed: false)
  private var gate = AccountGate()
  nonisolated let acceptances = Broadcast<Void>()
  nonisolated let retryDue = Broadcast<Void>(bufferingPolicy: .bufferingNewest(1))
  var backoff = Backoff()
  var retryTimer: Task<Void, Never>?
  var outage: (fault: SyncFault, began: ContinuousClock.Instant)?
  var unsendable: [String: Int64] = [:]
  var drained: [Lane: Int] = [:]
  /// 文件那一路在传的附件记录（`takeFile`）：后台通道不删它们，文件那一路不再交出（停下又开始同步时，上一轮的还在系统里传）。
  var fileUploads: Set<String> = []
  /// 碰到同步区不在的次数（`zoneMissing`）：发出时记下它的上传（`OutgoingBatch.zoneEpoch`），回来时区已换过就不记账（`sent`）。
  var zoneEpoch = 0
  /// 上传时有条带着版本号的记录服务器说没有（unknownItem）：可能是区被删了又建（别处删除了全部数据），下一批先对一次区的生日（`RecordSender.ready`），
  /// 对过才把它当新记录重传；否则这台会把旧数据传进别处刚清空的新区。
  var zoneDoubted = false
  var zoneCheck: (epoch: Int, doubted: Bool) { (zoneEpoch, zoneDoubted) }
  /// 收到上传回复的记录各是第几个回复（`ZonePuller.fresh`），拉取每发一个请求清一次。
  var replies: (count: Int, at: [String: Int]) = (0, [:])
  var quotaTimer: Task<Void, Never>?

  struct Facts {
    var status = SyncStatus.starting
    var sending = false
    var catchingUp = false
    var catchUpProgress: Double?
    var holding: Hold?
    var reconciled = false
    var issues: [SyncIssue] = []
    var alerts = AlertSubscriptionStatus.off
    var filesHeldUntil: ContinuousClock.Instant?

    /// 「同步出错」不存：连得上、没有更具体的状态要说时，问题清单里有没发出去的就是它。
    func shown(accountUnconfirmed: Bool) -> SyncStatus {
      switch status {
      case .needsDecision, .outdated, .noAccount, .accountRestricted: status
      case _ where accountUnconfirmed: .accountUnavailable
      case .starting, .idle: issues.contains(where: \.isFailure) ? .failed : status
      default: status
      }
    }

    func state(accountUnconfirmed: Bool) -> SyncState {
      let shown = shown(accountUnconfirmed: accountUnconfirmed)
      return SyncState(
        status: shown, busy: shown == .idle && (sending || catchingUp || holding?.server == true), issues: issues, alerts: alerts, catchingUp: catchingUp,
        catchUpProgress: catchUpProgress, reconciled: reconciled, filesOverQuota: filesHeldUntil != nil)
    }
  }

  var facts = Facts() {
    didSet { publish() }
  }

  var state: SyncState { facts.state(accountUnconfirmed: gate.current == .unconfirmed) }

  private func publish() {
    let state = state
    guard state != published else { return }
    published = state
    states.yield(state)
  }

  func use(_ gate: AccountGate) {
    self.gate = gate
    publish()
  }

  func gateChanged() { publish() }
  var status: SyncStatus { facts.status }
  var issues: [SyncIssue] { facts.issues }

  init(store: CueStore, zoneID: CKRecordZone.ID) {
    self.store = store
    self.zoneID = zoneID
  }

  deinit {
    retryTimer?.cancel()
    quotaTimer?.cancel()
  }

  nonisolated var stateUpdates: AsyncStream<SyncState> { states.stream() }

  var canSync: Bool {
    !stopped && gate.current == .open && ![.noAccount, .accountRestricted].contains(status)
  }

  var stopped: Bool { needsDecision != nil || status == .outdated }

  var alertSubscription: AlertSubscriptionStatus { facts.alerts }
  func setAlerts(_ alerts: AlertSubscriptionStatus) { facts.alerts = alerts }

  func resolve(_ resolution: SyncResolution) async throws {
    guard needsDecision != nil else { return }
    switch resolution {
    case .uploadLocal: try await store.resetSyncMetadata()
    case .eraseLocal: try await store.eraseContents()
    }
    restarted()
  }

  /// 删除全部数据时云端已删、本机清空之后：照新装的样子重来，记过的问题与暂停都不再算。
  func erased() async throws {
    try await store.eraseContents()
    facts.issues = []
    restarted()
  }

  private func restarted() {
    unsendable = [:]
    drained = [:]
    clearHolds()
    facts.reconciled = false
    facts.status = .starting
  }

  func setSending(_ busy: Bool) { facts.sending = busy }

  /// 拉取要发一个请求：之前的回复都早于它取回的，不用再记。交回此刻的回复数，取回后拿它认哪些回复晚于请求（`stale`）。
  /// 靠同一时刻只有一路拉取（`ZonePuller` 一次只跑一遍）：并发的两路会互相清掉对方还要认的回复。
  func beginPullRequest() -> Int {
    replies.at = [:]
    return replies.count
  }

  var replyCount: Int { replies.count }

  /// 取回的这几条里，请求发出后（第 `since` 个回复之后）收到过回复、而回复记下的服务器版本又不是取回的这一版的。
  func stale(_ fetched: [(record: CKRecord, since: Int)]) async throws -> [CKRecord.ID] {
    var stale: [CKRecord.ID] = []
    for (record, since) in fetched where replies.at[record.recordID.recordName].map({ $0 > since }) == true {
      let known = try await store.systemFields(of: record.recordID.recordName).flatMap(RecordMapper.decodeSystemFields)
      if known?.recordChangeTag != record.recordChangeTag { stale.append(record.recordID) }
    }
    return stale
  }

  func setCatchingUp(_ busy: Bool) {
    var next = facts
    next.catchingUp = busy
    if !busy { next.catchUpProgress = nil }
    facts = next
  }

  func setCatchUpProgress(_ fraction: Double) { facts.catchUpProgress = fraction }

  func token() async throws -> Data? {
    let token = try await store.syncState(ZonePuller.tokenKey)
    facts.reconciled = token != nil
    return token
  }

  func setToken(_ token: Data?) async throws {
    try await store.setSyncState(ZonePuller.tokenKey, token)
    facts.reconciled = token != nil
  }

  /// 这一版同步、而上次追赶完时（`notePulledFields`）还不认得的列，按表：新版加的列与表，旧版拉取时不要、不认，令牌照样往前走。
  /// 有就要再追赶一遍、这几张表按记录名全部重取（`ZonePuller.catchUp`）；补齐之前上传不替这些列发空值（`record(for:unpulled:)`），
  /// 落库时本机为空的取服务器上的（`CueStore.applyRemote` 的 `filling`）：否则升级后一改，整条上传就把别台写的这几列清空。
  func unpulledColumns() async throws -> [Table: Set<String>] {
    let pulled: Set<String>
    if let stored = try await store.syncState(Self.pulledFieldsKey) {
      pulled = Set(String(decoding: stored, as: UTF8.self).split(separator: "\n").map(String.init))
    } else {
      // 没记过：从没拉过的不缺什么；拉过的是会记这份之前的版本拉的，不知道当时认得哪些，全当没拉到。
      pulled = try await store.syncState(ZonePuller.tokenKey) == nil ? Set(Self.syncedFields) : []
    }
    var unpulled: [Table: Set<String>] = [:]
    for table in Table.synced {
      let missing = Set(table.syncedFields.map(\.name).filter { $0 != "id" && !pulled.contains("\(table.rawValue).\($0)") })
      if !missing.isEmpty { unpulled[table] = missing }
    }
    return unpulled
  }

  func notePulledFields() async throws {
    try await store.setSyncState(Self.pulledFieldsKey, Self.encode(Self.syncedFields))
    try await store.setSyncState(Self.refetchedKey, nil)
  }

  /// 补列的重取（`ZonePuller.catchUp` 的 `refetching`）已经按记录名取到了哪一条：重取是按记录名的顺序一批批来的，取完一批记一次。
  /// 追赶被打断（切到后台、被划掉、断网）后再来时，这几张表里名字不大于它的不再无条件重取，同别的记录一样只在版本不同时取：
  /// 不记的话每次从头重取整个同步区，库大的在手机上一次前台取不完，就永远取不完。
  /// 只对同一份要补的列算数（`mark`）：中途又升级、要补的列变了，之前取的那些没带新的列，从头再取。
  func refetchedThrough(_ unpulled: [Table: Set<String>]) async throws -> String? {
    guard let stored = try await store.syncState(Self.refetchedKey) else { return nil }
    let parts = String(decoding: stored, as: UTF8.self).split(separator: "\n", maxSplits: 1)
    return parts.count == 2 && parts[0] == Self.mark(unpulled) ? String(parts[1]) : nil
  }

  func noteRefetched(through name: String, of unpulled: [Table: Set<String>]) async throws {
    try await store.setSyncState(Self.refetchedKey, Data("\(Self.mark(unpulled))\n\(name)".utf8))
  }

  private static func mark(_ unpulled: [Table: Set<String>]) -> String {
    let columns = unpulled.flatMap { table, columns in columns.map { "\(table.rawValue).\($0)" } }.sorted()
    return SHA256.hash(data: encode(columns)).map { String(format: "%02x", $0) }.joined()
  }

  /// 落库失败的记录（`applyFetched`），记录名 → 表：令牌照样往前走，之后每次拉取按记录名重取（`ZonePuller.retryUnapplied`），落进去了才划掉。
  func unappliedRecords() async throws -> [String: Table] {
    guard let stored = try await store.syncState(Self.unappliedKey) else { return [:] }
    return try JSONDecoder().decode([String: Table].self, from: stored)
  }

  func loadToken() async {
    do { _ = try await token() } catch { failed(error) }
  }

  func pulled(_ modifications: [CKRecord], _ deletions: [(id: CKRecord.ID, recordType: String)]) async throws {
    guard canSync else { throw SyncPaused() }
    try meet(modifications)
    try await noteZoneBirth(modifications.first { $0.recordType == PeerFloor.recordType })
    guard !modifications.isEmpty || !deletions.isEmpty else { return }
    try await applyFetched(modifications, deletions)
  }

  func meet(_ records: [CKRecord]) throws {
    guard let floor = PeerFloor.version(in: records), floor > CueStore.supportedSchemaVersions.upperBound else { return }
    facts.status = .outdated
    throw SyncPaused()
  }

  var needsDecision: SyncDecision? {
    if case .needsDecision(let decision) = status { decision } else { nil }
  }

  func accountStatus(_ account: CKAccountStatus, from check: AccountGate.Check) {
    guard !stopped, gate.admits(check) else { return }
    switch account {
    case .available:
      if [.noAccount, .accountRestricted, .accountUnavailable].contains(status) { facts.status = .starting }
    case .noAccount: facts.status = .noAccount
    case .restricted: facts.status = .accountRestricted
    case .temporarilyUnavailable, .couldNotDetermine: facts.status = .accountUnavailable
    @unknown default: facts.status = .accountUnavailable
    }
  }

  func account(_ name: String, from check: AccountGate.Check) async {
    guard !stopped, gate.admits(check) else { return }
    let gate = gate
    do {
      let match = try await store.matchAccount(Data(name.utf8), key: Self.accountKey) { gate.admits(check) }
      guard match == .switched, !stopped, gate.admits(check) else { return }
      facts.status = .needsDecision(.accountSwitched)
    } catch {
      guard gate.admits(check) else { return }
      failed(error)
    }
  }

  func accountFailed(_ error: any Error, from check: AccountGate.Check) {
    guard gate.admits(check) else { return }
    if SyncFault(error).isOffline { failed(error) } else { accountStatus(.couldNotDetermine, from: check) }
  }

  /// 同步区不在了：任何一路（拉取、上传的回复、文件、门槛）先碰到都走这里。推过或拉过的本机停下等用户决定（`needsDecision`），
  /// 不由碰到的那一路建区接着传：建了新区，别的设备的旧令牌只换来 changeTokenExpired，追赶会把"推过而新区里没有"的本机记录当成别处删的删掉。
  /// 交回之后还能不能同步：从没同步过的能，下次对门槛时（`PeerFloor.settle`，`zoneEpoch` 变了的上传都先对）连门槛一起建区。
  @discardableResult
  func zoneMissing(deletedByUser: Bool) async -> Bool {
    guard !stopped else { return false }
    zoneEpoch += 1
    do {
      let hadToken = try await token() != nil
      let pushedAny = try await !store.syncedRecords().isEmpty
      let synced = hadToken || pushedAny
      try await setToken(nil)
      if synced { facts.status = .needsDecision(deletedByUser ? .cloudDataDeleted : .cloudDataReset) }
    } catch {
      failed(error)
      return false
    }
    return canSync
  }

  /// 对一下区的生日（门槛记录 `PeerFloor` 的创建时刻，区删了再建就换了）：对门槛（每次开始上传前）与追赶列出全区时。
  /// 别台在用户决定后建了新区，本机的旧令牌只换来 changeTokenExpired（CloudKit 开发环境 2026-12-04 核实），从这里进追赶。
  /// 记下的对不上（或门槛没了）就是区被删过，同碰到区不在；没记下就记下这次的。
  func confirmZone(floor: CKRecord?) async throws {
    if let known = try await store.syncState(Self.zoneBirthKey), known != Self.birth(of: floor) {
      guard await zoneMissing(deletedByUser: false) else { throw SyncPaused() }
      try await store.setSyncState(Self.zoneBirthKey, nil)
    }
    try await noteZoneBirth(floor)
    zoneDoubted = false
  }

  /// 拉到门槛时还没记下区的生日就记下：追赶之外也要记，本机第一次追赶时门槛可能还没建。
  private func noteZoneBirth(_ floor: CKRecord?) async throws {
    guard let birth = Self.birth(of: floor), try await store.syncState(Self.zoneBirthKey) == nil else { return }
    try await store.setSyncState(Self.zoneBirthKey, birth)
  }

  private static func birth(of floor: CKRecord?) -> Data? { floor?.creationDate.map { Data("\($0.timeIntervalSince1970)".utf8) } }

  func succeeded() {
    connected()
    noteRecovered()
    guard !stopped else { return }
    var next = facts
    next.issues.removeAll { $0.kind == .request }
    if [.starting, .offline, .accountUnavailable].contains(next.status) { next.status = .idle }
    facts = next
  }

  @discardableResult
  func failed(_ error: any Error, kind: SyncIssue.Kind = .request, recordType: String? = nil, recordName: String? = nil) -> SyncFault {
    let fault = SyncFault(error)
    guard !stopped else { return fault }
    switch fault {
    case .offline: if [.idle, .starting].contains(status) { facts.status = .offline }
    case .account(let status): facts.status = status
    case .wait: break
    case .rejected:
      report(SyncIssue.Problem(error), detail: error.diagnosis, kind: kind, recordType: recordType, recordName: recordName, reason: error.brief)
    }
    noteWaiting(fault, error)
    return fault
  }

  func report(
    _ problem: SyncIssue.Problem, detail: String? = nil, kind: SyncIssue.Kind, recordType: String?, recordName: String?, reason: String? = nil
  ) {
    var next = facts
    let issue = SyncIssue(kind: kind, recordType: recordType, recordName: recordName, problem: problem, detail: detail)
    if !next.issues.contains(where: { $0.sameAs(issue) }) {
      Self.syncLog.error(
        "同步问题（\(String(describing: kind), privacy: .public)）：\(String(describing: problem), privacy: .public) \(recordType ?? "", privacy: .public) \(recordName?.prefix(8) ?? "", privacy: .public) \(reason ?? "", privacy: .public)")
    }
    next.issues.removeAll { $0.sameAs(issue) }
    next.issues.append(issue)
    if next.issues.count > Self.issueLimit { next.issues.removeFirst(next.issues.count - Self.issueLimit) }
    facts = next
  }

  nonisolated func recordID(_ name: String) -> CKRecord.ID { CKRecord.ID(recordName: name, zoneID: zoneID) }
}

struct SyncPaused: Error {}

enum AccountMatch { case recorded, same, switched }

extension CueStore {
  fileprivate func matchAccount(_ current: Data, key: String, latest: @Sendable () -> Bool) throws -> AccountMatch? {
    guard latest() else { return nil }
    guard let last = try syncState(key) else {
      try setSyncState(key, current)
      return .recorded
    }
    return last == current ? .same : .switched
  }
}
