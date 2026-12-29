import CloudKit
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
  static let scanKey = "zoneScan"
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
  /// 请求说账号不可用（`SyncFault.accountDoubted`）：叫 `CloudSync` 再认一次账号。
  nonisolated let accountDoubts = Broadcast<Void>(bufferingPolicy: .bufferingNewest(1))
  /// 全区扫描还欠着下一页（`ZonePuller` 每次拉取只走一页，交回时叫一声）。
  nonisolated let scanOwed = Broadcast<Void>(bufferingPolicy: .bufferingNewest(1))
  var backoff = Backoff()
  var retryTimer: Task<Void, Never>?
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
    var outage: (fault: SyncFault, began: ContinuousClock.Instant)?
    var reconciled = false
    var issues: [SyncIssue] = []
    var alerts = AlertSubscriptionStatus.off
    var filesHeldUntil: ContinuousClock.Instant?

    /// 「同步出错」不存：连得上、没有更具体的状态要说时，问题清单里有没发出去的就是它。
    func shown(accountUnconfirmed: Bool) -> SyncStatus {
      switch status {
      case .needsDecision, .outdated, .noAccount, .accountRestricted, .accountUnavailable: status
      case _ where accountUnconfirmed: .accountUnconfirmed
      // 空间满一直停着，其间连不上说连不上：满着时拉取照常，这一刻不是
      case .quotaExceeded where outage?.fault.isOffline == true: .offline
      case .starting, .idle: issues.contains(where: \.isFailure) ? .failed : status
      default: status
      }
    }

    func state(accountUnconfirmed: Bool) -> SyncState {
      let shown = shown(accountUnconfirmed: accountUnconfirmed)
      return SyncState(
        status: shown, busy: shown == .idle && (sending || catchingUp || catchUpProgress != nil || holding?.server == true), issues: issues, alerts: alerts,
        catchingUp: catchingUp,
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
    !stopped && gate.opens() && !signedOut
  }

  /// 只由认账号写（`accountStatus`），请求的失败不改它。
  private var signedOut: Bool { [.noAccount, .accountRestricted].contains(status) }

  var stopped: Bool { needsDecision != nil || status == .outdated }

  /// 等着也不会自己好：没登录，或停下等他决定、等更新。
  var halted: Bool { stopped || signedOut }

  var alertSubscription: AlertSubscriptionStatus { facts.alerts }
  func setAlerts(_ alerts: AlertSubscriptionStatus) { facts.alerts = alerts }

  func resolve(_ resolution: SyncResolution) async throws {
    switch resolution {
    case .uploadLocal:
      guard needsDecision != nil else { return }
      try await store.resetSyncMetadata()
    // 不管还等不等决定都清：确认之后账号正好换了回来，不清就成了说删了、其实没删
    case .eraseLocal: try await store.eraseContents()
    }
    restarted()
  }

  /// 删除全部数据时云端已删、本机清空之后：照新装的样子重来。
  func erased() async throws {
    try await store.eraseContents()
    restarted()
  }

  /// 换了一份云端或本机重新开始：记过的问题与暂停都是之前那份的，不再算。
  private func restarted() {
    facts.issues = []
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

  /// 一次拉取交回时：还在不在追积压；全区扫描不再往下走的（扫完了、出错了）收起几成。
  func pullEnded(catchingUp: Bool, scanning: Bool) {
    var next = facts
    next.catchingUp = catchingUp
    if !scanning { next.catchUpProgress = nil }
    facts = next
  }

  func token() async throws -> Data? {
    let token = try await store.syncState(ZonePuller.tokenKey)
    facts.reconciled = token != nil
    return token
  }

  /// 令牌没了（作废、同步区不在了）就得从头扫一遍，扫到一半的那一遍一起丢：它开始时没标过哪些还没扫到（`beginScan`），
  /// 拿它接着扫，别处删了的就留在本机。
  func setToken(_ token: Data?) async throws {
    try await store.setSyncState(token == nil ? [ZonePuller.tokenKey: nil, Self.scanKey: nil] : [ZonePuller.tokenKey: token])
    facts.reconciled = token != nil
  }

  /// 这一版同步、而上次扫完全区时（`finishScan`）还不认得的列，按表：新版加的列与表，旧版拉取时不要、不认，令牌照样往前走。
  /// 有就要把全区再扫一遍（`ZonePuller.scan`）；扫完之前上传不替这些列发空值（`record(for:unpulled:)`），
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
      // 登着而请求说账号不可用：等重试成了才算好（`succeeded`），不先说成正在连接
      if signedOut || facts.outage?.fault.accountDoubted != true && [.accountUnavailable, .accountUnconfirmed].contains(status) { facts.status = .starting }
    case .noAccount, .restricted:
      facts.status = account == .noAccount ? .noAccount : .accountRestricted
      // 疑问有了答案：登上后当场接着同步
      accountSettled()
    case .temporarilyUnavailable: facts.status = .accountUnavailable
    case .couldNotDetermine: facts.status = .accountUnconfirmed
    @unknown default: facts.status = .accountUnconfirmed
    }
  }

  /// 等着决定「区不在了」的照样认：换账号后新账号下没有这个区，通知到之前发出的请求先碰到的是区不在（`zoneMissing`），
  /// 哪个先到都该落在「账号换了」。
  /// 交回是不是停在「账号换了」、又登回了原来的：换账号前后发出的请求还没收完，这里不撤掉那次停下，由 `CloudSync` 停掉这一轮再撤（`returned`）。
  func account(_ name: String, from check: AccountGate.Check) async -> Bool {
    guard status != .outdated, gate.admits(check) else { return false }
    let gate = gate
    do {
      let match = try await store.matchAccount(Data(name.utf8), key: Self.accountKey) { gate.admits(check) }
      guard status != .outdated, gate.admits(check) else { return false }
      switch match {
      case .switched: facts.status = .needsDecision(.accountSwitched)
      case .same where status == .needsDecision(.accountSwitched): return true
      case .same, .recorded, nil: break
      }
    } catch {
      guard gate.admits(check) else { return false }
      failed(error)
    }
    return false
  }

  /// 登回了原来的账号，停着的那一轮也停完了：不用再决定。
  func returned() { if needsDecision == .accountSwitched { restarted() } }

  func accountFailed(_ error: any Error, from check: AccountGate.Check) {
    guard gate.admits(check) else { return }
    if SyncFault(error).isOffline { failed(error) } else { accountStatus(.couldNotDetermine, from: check) }
  }

  /// 同步区不在了：任何一路（拉取、上传的回复、文件、门槛）先碰到都走这里。推过或拉过的本机停下等用户决定（`needsDecision`），
  /// 不由碰到的那一路建区接着传：建了新区，别的设备的旧令牌只换来 changeTokenExpired，全区扫描会把"推过而新区里没有"的本机记录当成别处删的删掉。
  /// 交回之后还能不能同步：从没同步过的能，下次对门槛时（`PeerFloor.settle`，`zoneEpoch` 变了的上传都先对）连门槛一起建区。
  @discardableResult
  func zoneMissing(deletedByUser: Bool) async -> Bool {
    guard !stopped else { return false }
    zoneEpoch += 1
    do {
      let hadToken = try await token() != nil
      let pushedAny = try await store.hasSynced()
      let synced = hadToken || pushedAny
      try await setToken(nil)
      // 上面几次读写资料库都会让出去：途中已停下的（核对账号认出换了账号 `account`、拉到更高的门槛 `meet`）不盖掉，那才是真因
      if synced, !stopped { facts.status = .needsDecision(deletedByUser ? .cloudDataDeleted : .cloudDataReset) }
    } catch {
      failed(error)
      return false
    }
    return canSync
  }

  /// 问一次门槛、对一下区的生日（门槛记录 `PeerFloor` 的创建时刻，区删了再建就换了）：对门槛（每次开始上传前）与全区扫描开始前（`ZonePuller.scan`）。
  /// 别台在用户决定后建了新区，本机的旧令牌只换来 changeTokenExpired（CloudKit 开发环境 2026-12-04 核实），从这里进全区扫描。
  /// 记着的对不上（或门槛没了）就是区被删过，同碰到区不在；没记下就记下这次的。
  /// 问的途中记着的生日变了，这份回答就分不出与它谁先谁后，不比、再问：上传与扫描各问各的，头一次同步时上传建好门槛、记下生日，
  /// 扫描问得早的那份回答里还没有门槛；区真被删过时一路认了新区，另一路手里还是旧生日。
  /// 回「区不在」的一样是回答：头一次同步时它在路上慢，等到时上传已经建好区、传了第一批，照它认就成了「有设备删除了全部数据」。
  @discardableResult
  func confirmZone(asking ask: @Sendable () async throws -> CKRecord?) async throws -> CKRecord? {
    var known: Data?
    var answer: Result<CKRecord?, CKError>
    repeat {
      known = try await store.syncState(Self.zoneBirthKey)
      do { answer = .success(try await ask()) } catch let error as CKError where [.zoneNotFound, .userDeletedZone].contains(error.code) { answer = .failure(error) }
    } while try await store.syncState(Self.zoneBirthKey) != known
    let floor = try answer.get()
    if let known, known != Self.birth(of: floor) {
      guard await zoneMissing(deletedByUser: false) else { throw SyncPaused() }
      try await store.setSyncState(Self.zoneBirthKey, nil)
    }
    try await noteZoneBirth(floor)
    zoneDoubted = false
    return floor
  }

  /// 拉到门槛时还没记下区的生日就记下：扫描开始时之外也要记，本机第一次扫描时门槛可能还没建。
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
    if [.starting, .offline, .accountUnavailable, .accountUnconfirmed].contains(next.status) { next.status = .idle }
    facts = next
  }

  @discardableResult
  func failed(_ error: any Error, kind: SyncIssue.Kind = .request, recordType: String? = nil, recordName: String? = nil) -> SyncFault {
    let fault = SyncFault(error)
    guard !stopped else { return fault }
    switch fault {
    case .offline: if [.idle, .starting].contains(status) { facts.status = .offline }
    case .account(let account): if !signedOut { facts.status = account }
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
