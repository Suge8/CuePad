import CloudKit
import CueStore
import Foundation

actor ZonePuller {
  static let tokenKey = "zoneToken"
  static let fieldsWithoutFiles = Array(Set(Table.synced.flatMap(\.columns)).subtracting(["id"]).union([PeerFloor.field])).sorted()

  private let source: any ZoneChangeSource
  private let coordinator: SyncCoordinator
  private let generation: SyncGeneration
  private var running: (id: UUID, task: Task<SyncPullResult, any Error>)?
  private var queued: (id: UUID, task: Task<SyncPullResult, any Error>)?
  private var owed = false

  init(source: any ZoneChangeSource, coordinator: SyncCoordinator, generation: SyncGeneration = SyncGeneration()) {
    self.source = source
    self.coordinator = coordinator
    self.generation = generation
  }

  func stop() async {
    generation.end()
    let tasks = [running?.task, queued?.task].compactMap { $0 }
    tasks.forEach { $0.cancel() }
    for task in tasks { _ = await task.result }
  }

  private var store: CueStore { coordinator.store }

  @discardableResult
  func pull() async throws -> SyncPullResult {
    guard !generation.isOver else { return .incomplete }
    if let queued { return try await wait(queued.task) }
    let id = UUID()
    let previous = running?.task
    let task = Task {
      _ = await previous?.result
      return try await self.run(id)
    }
    if previous == nil { running = (id, task) } else { queued = (id, task) }
    return try await wait(task)
  }

  private func wait(_ task: Task<SyncPullResult, any Error>) async throws -> SyncPullResult {
    do {
      return try await generation.outcome(of: task)
    } catch is CancellationError where generation.isOver {
      return .incomplete
    }
  }

  private func run(_ id: UUID) async throws -> SyncPullResult {
    if queued?.id == id {
      running = queued
      queued = nil
    }
    defer { if running?.id == id { running = nil } }
    guard !generation.isOver, await coordinator.canSync else { return .incomplete }
    let changed: Bool
    do {
      do {
        changed = try await drain()
      } catch let error as CKError where error.code == .changeTokenExpired {
        try live()
        try await coordinator.setToken(nil)
        changed = try await drain()
      }
    } catch where generation.isOver {
      throw CancellationError()
    } catch let error as CKError where [.zoneNotFound, .userDeletedZone].contains(error.code) {
      await coordinator.zoneMissing(deletedByUser: error.code == .userDeletedZone)
      return .incomplete
    } catch is RetryHeld {
      return .incomplete
    } catch {
      if !(error is SyncPaused) {
        let fault = await coordinator.failed(error)
        if fault.isWait || fault.retryAfter != nil {
          owed = true
          await coordinator.hold(fault, waiting: true)
        }
      }
      throw error
    }
    try live()
    await coordinator.succeeded()
    return changed ? .newData : .noData
  }

  func due() async {
    guard owed else { return }
    owed = false
    _ = try? await pull()
  }

  private func admitted() async throws {
    try live()
    owed = true
    guard await coordinator.admits(.pull) else { throw RetryHeld() }
    owed = false
  }

  private func live() throws {
    if generation.isOver { throw CancellationError() }
  }

  private func drain() async throws -> Bool {
    let changed: Bool
    do {
      changed = try await drainPages()
    } catch {
      await coordinator.setCatchingUp(false)
      throw error
    }
    await coordinator.setCatchingUp(false)
    return changed
  }

  private func changes(since token: Data?, keys: [String]) async throws -> ZoneChangeBatch {
    try await hedged(after: RequestLimits.hedge, timing: store.timing) { [source] in
      try await self.admitted()
      return try await source.changes(since: token, keys: keys)
    }
  }

  /// 请求在路上时收到了其中几条的上传回复：上传若在取回之后才落到服务器，取回的就比回复里的旧，照它落库会把刚确认的内容退回旧字（卡片闪回），
  /// 要等下一次拉取才改回，其间在旧字上再改还会把自己刚才那段挤成冲突副本。分不出哪个先落到服务器（版本标签没有先后），这几条按记录名重取当前版本代替；
  /// 重取时又来了回复就再取。服务器上已没有的不落：删除在取回之后，会在之后的变更里到。
  private func fresh(_ records: [CKRecord], since: Int) async throws -> [CKRecord] {
    var fetched = records.map { (record: $0, since: since) }
    while case let stale = try await coordinator.stale(fetched), !stale.isEmpty {
      let since = await coordinator.replyCount
      try await admitted()
      let current = try await source.records(stale)
      try live()
      let byID = Dictionary(current.map { ($0.recordID, $0) }, uniquingKeysWith: { $1 })
      fetched = fetched.compactMap { stale.contains($0.record.recordID) ? byID[$0.record.recordID].map { ($0, since) } : $0 }
    }
    return fetched.map(\.record)
  }

  /// 一次拉取两件事，先后有讲究。先从令牌起拉新的变更：别台刚写的最先到，不排在补旧账后面。
  /// 再看全区要不要从头扫一遍（`scan`）：从没拉过、令牌作废了，或升级后有上次没拉到的列（`SyncCoordinator.unpulledColumns`）。
  private func drainPages() async throws -> Bool {
    var changed = false
    let token = try await coordinator.token()
    if let token { changed = try await follow(token) { try await self.coordinator.setToken($0.token) }.changed }
    let unpulled = try await coordinator.unpulledColumns()
    if token == nil || !unpulled.isEmpty { changed = try await scan() || changed }
    return try await retryUnapplied() || changed
  }

  /// 从 `token` 起一页页取同步区的变更落库，取到头，交回最后的令牌。每落一页交给 `save` 记下走到哪：没落库的页不挪令牌。
  /// `scanning`：认不出的记录类型跳过，不像平常拉取那样报成"更新的版本写的"（`applyFetched`）——全区里还留着早已下线的类型，从头扫每遍都会碰到。
  private func follow(_ token: Data?, scanning: Bool = false, save: (ZoneChangeBatch) async throws -> Void) async throws -> (token: Data, changed: Bool) {
    var token = token
    var changed = false
    var batch: ZoneChangeBatch
    repeat {
      let since = await coordinator.beginPullRequest()
      batch = try await changes(since: token, keys: Self.fieldsWithoutFiles)
      if scanning { batch.modifications.removeAll { $0.recordType != PeerFloor.recordType && RecordMapper.table(named: $0.recordType) == nil } }
      if batch.moreComing { await coordinator.setCatchingUp(true) }
      try live()
      batch.modifications = try await fresh(batch.modifications, since: since)
      try await coordinator.pulled(batch.modifications, batch.deletions)
      changed = changed || !batch.modifications.isEmpty || !batch.deletions.isEmpty
      try live()
      if batch.token != token { try await save(batch) }
      token = batch.token
    } while batch.moreComing
    return (batch.token, changed)
  }

  /// 全区从头扫一遍：不带令牌起拉，云端现有的每条记录连内容一页页都来一次，落库走平常拉取的那一条路。
  /// 走到哪每页存一次（`SyncCoordinator.ZoneScan`），打断了下次接着走；扫描用自己的令牌，不动平常拉取的那个。
  /// 开始前对一次区的生日（`confirmZone`）：区被删了重建过的不扫，等用户决定。途中才重建的，存下的令牌换来 changeTokenExpired，从头再来时对上。
  /// 否决先列出全区的名字与版本、再按记录名取不一样的：列名字那一遍没法存进度（列到的名字定了哪些本机记录该删，隔一次启动就不作数），
  /// 一万多条要连续几十个请求，手机上一次前台走不完就永远卡在那里，其间连新的变更也拉不到。
  private func scan() async throws -> Bool {
    await coordinator.setCatchingUp(true)
    let began = ContinuousClock.now
    var place: SyncCoordinator.ZoneScan
    if let reached = try await coordinator.scanInProgress() {
      place = reached
    } else {
      try await admitted()
      let floor = try await source.records([PeerFloor(zoneID: coordinator.zoneID).id])
      try live()
      try await coordinator.meet(floor)
      try await coordinator.confirmZone(floor: floor.first)
      place = try await coordinator.beginScan()
    }
    let resumedAt = place.landed
    SyncCoordinator.syncLog.notice("全区扫描：从第 \(resumedAt, privacy: .public) 条接着，开始时本机记着 \(place.expected, privacy: .public) 条")
    await coordinator.show(place)
    let (token, changed) = try await follow(place.token, scanning: true) { [coordinator] page in
      place.token = page.token
      place.landed += page.modifications.count
      try await coordinator.scanned(page, place)
    }
    try live()
    let pruned = try await coordinator.finishScan(at: token)
    SyncCoordinator.syncLog.notice(
      "全区扫完：共 \(place.landed, privacy: .public) 条，这次取了 \(place.landed - resumedAt, privacy: .public) 条、用了 \(ContinuousClock.now - began, privacy: .public)")
    return pruned || changed
  }

  /// 之前落库失败的记录按记录名重取（`SyncCoordinator.unappliedRecords`）；服务器上已没有的照删除落。
  private func retryUnapplied() async throws -> Bool {
    let unapplied = try await coordinator.unappliedRecords()
    guard !unapplied.isEmpty else { return false }
    let ids = unapplied.keys.sorted().map(coordinator.recordID)
    let found = Set(try await fetch(ids).map(\.recordID))
    let gone = ids.filter { !found.contains($0) }.compactMap { id in unapplied[id.recordName].map { (id, $0.rawValue) } }
    if !gone.isEmpty {
      try live()
      try await coordinator.pulled([], gone)
    }
    return !found.isEmpty || !gone.isEmpty
  }

  /// 按记录名分批取当前版本落库，交回服务器上还在的。
  private func fetch(_ wanted: [CKRecord.ID]) async throws -> [CKRecord] {
    var fetched: [CKRecord] = []
    for start in stride(from: 0, to: wanted.count, by: CloudKitLimits.recordsPerRequest) {
      let ids = Array(wanted[start..<min(start + CloudKitLimits.recordsPerRequest, wanted.count)])
      let since = await coordinator.beginPullRequest()
      try await admitted()
      let records = try await fresh(try await source.records(ids), since: since)
      try live()
      try await coordinator.pulled(records, [])
      fetched += records
    }
    return fetched
  }
}
