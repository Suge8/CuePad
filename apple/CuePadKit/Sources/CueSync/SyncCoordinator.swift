import CloudKit
import CueStore
import Foundation
import os

actor SyncCoordinator {
  static let issueLimit = 50
  static let log = Logger(subsystem: AppIdentity.id, category: "delivery")
  static let syncLog = Logger(subsystem: AppIdentity.id, category: "sync")
  static let accountKey = "account"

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
  /// 收到上传回复的记录各是第几个回复（`ZonePuller.fresh`），拉取每发一个请求清一次。
  var replies: (count: Int, at: [String: Int]) = (0, [:])
  var quotaTimer: Task<Void, Never>?

  struct Facts {
    var status = SyncStatus.starting
    var sending = false
    var catchingUp = false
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
        reconciled: reconciled, filesOverQuota: filesHeldUntil != nil)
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
    case .eraseLocal: try await store.eraseSyncedData()
    }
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

  func setCatchingUp(_ busy: Bool) { facts.catchingUp = busy }

  func token() async throws -> Data? {
    let token = try await store.syncState(ZonePuller.tokenKey)
    facts.reconciled = token != nil
    return token
  }

  func setToken(_ token: Data?) async throws {
    try await store.setSyncState(ZonePuller.tokenKey, token)
    facts.reconciled = token != nil
  }

  func loadToken() async {
    do { _ = try await token() } catch { failed(error) }
  }

  func pulled(_ modifications: [CKRecord], _ deletions: [(id: CKRecord.ID, recordType: String)]) async throws {
    guard canSync else { throw SyncPaused() }
    try meet(modifications)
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

  func zoneMissing(deletedByUser: Bool) async {
    guard !stopped else { return }
    do {
      let hadToken = try await token() != nil
      let pushedAny = try await !store.syncedRecords().isEmpty
      let synced = hadToken || pushedAny
      try await setToken(nil)
      if synced { facts.status = .needsDecision(deletedByUser ? .cloudDataDeleted : .cloudDataReset) }
    } catch {
      failed(error)
    }
  }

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

  func recordID(_ name: String) -> CKRecord.ID { CKRecord.ID(recordName: name, zoneID: zoneID) }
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
