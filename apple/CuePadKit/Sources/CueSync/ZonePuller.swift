import CloudKit
import CueStore
import Foundation

actor ZonePuller {
  static let tokenKey = "zoneToken"
  static let versionKeys = [PeerFloor.field]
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

  private func drainPages() async throws -> Bool {
    var token = try await coordinator.token()
    var changed = false
    let unpulled = try await coordinator.unpulledColumns()
    if token == nil || !unpulled.isEmpty {
      await coordinator.setCatchingUp(true)
      let caught = try await catchUp(refetching: unpulled)
      (token, changed) = (caught.token, caught.changed)
      try live()
      try await coordinator.setToken(token)
      try await coordinator.notePulledFields()
    }
    var batch: ZoneChangeBatch
    repeat {
      let since = await coordinator.beginPullRequest()
      batch = try await changes(since: token, keys: Self.fieldsWithoutFiles)
      if batch.moreComing { await coordinator.setCatchingUp(true) }
      try live()
      batch.modifications = try await fresh(batch.modifications, since: since)
      try await coordinator.pulled(batch.modifications, batch.deletions)
      changed = changed || !batch.modifications.isEmpty || !batch.deletions.isEmpty
      try live()
      if batch.token != token { try await coordinator.setToken(batch.token) }
      token = batch.token
    } while batch.moreComing
    return try await retryUnapplied() || changed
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

  /// 按记录名分批取当前版本落库，交回服务器上还在的。`landed`：每批落库后交出这一批要的那些。
  private func fetch(_ wanted: [CKRecord.ID], landed: (([CKRecord.ID]) async throws -> Void)? = nil) async throws -> [CKRecord] {
    var fetched: [CKRecord] = []
    for start in stride(from: 0, to: wanted.count, by: CloudKitLimits.recordsPerRequest) {
      let ids = Array(wanted[start..<min(start + CloudKitLimits.recordsPerRequest, wanted.count)])
      let since = await coordinator.beginPullRequest()
      try await admitted()
      let records = try await fresh(try await source.records(ids), since: since)
      try live()
      try await coordinator.pulled(records, [])
      fetched += records
      try await landed?(ids)
    }
    return fetched
  }

  /// `refetching`：这几张表本机上次拉取时还有没拉到的列（`SyncCoordinator.unpulledColumns`），版本标签没变也按记录名全部重取；
  /// 取到哪了每批记一次（`SyncCoordinator.refetchedThrough`），被打断后再来接着取。列出同步区的那一遍（下面的循环）每次都重来：
  /// 只要版本、不要内容，而它列到的名字定了哪些本机记录该删，隔一次启动再用会把其间新发上去的当成云端没有的。
  private func catchUp(refetching: [Table: Set<String>]) async throws -> (token: Data, changed: Bool) {
    let began = ContinuousClock.now
    let before = try await store.syncedRecords()
    var seen: [CKRecord.ID: (tag: String, table: Table)] = [:]
    var floor: CKRecord?
    var batch: ZoneChangeBatch
    var token: Data?
    repeat {
      batch = try await changes(since: token, keys: Self.versionKeys)
      try live()
      try await coordinator.meet(batch.modifications)
      floor = batch.modifications.first { $0.recordType == PeerFloor.recordType } ?? floor
      for record in batch.modifications {
        if let table = RecordMapper.table(named: record.recordType) { seen[record.recordID] = (record.recordChangeTag ?? "", table) }
      }
      for deletion in batch.deletions { seen[deletion.id] = nil }
      token = batch.token
    } while batch.moreComing
    try await coordinator.confirmZone(floor: floor)

    var through = refetching.isEmpty ? nil : try await coordinator.refetchedThrough(refetching)
    let wanted = try await differingOnServer(seen, refetching: Set(refetching.keys), through: through)
    SyncCoordinator.syncLog.notice(
      "追赶：列出 \(seen.count, privacy: .public) 条用了 \(ContinuousClock.now - began, privacy: .public)，要取 \(wanted.count, privacy: .public) 条；补列的表 \(refetching.count, privacy: .public) 张，上次取到 \(through ?? "（从头）", privacy: .public)")
    // 几成按云端的全部记录算，不按这一次要取的算：被打断后再来接着上次的数往上走，不从零开始
    let reports = wanted.count > CloudKitLimits.recordsPerRequest
    var left = wanted.count
    if reports { await coordinator.setCatchUpProgress(1 - Double(left) / Double(seen.count)) }
    let found = Set(try await fetch(wanted) { [coordinator] batch in
      left -= batch.count
      if reports { await coordinator.setCatchUpProgress(1 - Double(left) / Double(seen.count)) }
      guard !refetching.isEmpty, let last = batch.last else { return }
      // 这一批里也有版本不同才取的、名字在上次取到的那条之前的：记下的那条只往后走
      let reached = max(through ?? "", last.recordName)
      through = reached
      try await coordinator.noteRefetched(through: reached, of: refetching)
    }.map(\.recordID))
    for id in wanted where !found.contains(id) { seen[id] = nil }
    let changed = !found.isEmpty

    let names = Set(seen.keys.map(\.recordName))
    let after = try await store.syncedRecords()
    let gone = before.filter { name, version in !names.contains(name) && after[name]?.pushed == version.pushed }.sorted { $0.key < $1.key }
    if !gone.isEmpty {
      try live()
      try await coordinator.pulled([], gone.map { (CKRecord.ID(recordName: $0.key, zoneID: coordinator.zoneID), $0.value.table.rawValue) })
    }
    return (batch.token, changed || !gone.isEmpty)
  }

  private func differingOnServer(_ seen: [CKRecord.ID: (tag: String, table: Table)], refetching: Set<Table>, through: String?) async throws -> [CKRecord.ID] {
    var local = Set<String>()
    for table in Table.synced { local.formUnion(try await store.modifiedAts(in: table).keys) }
    let known = try await store.syncedSystemFields()
    // 服务器上的版本不是本机记下的那一版就取，交给合并去比：不只看比本机新不新，服务器的版本不总往前走（删后被旧版重建、对方时钟慢），
    // 本机也可能没记下自己发的那版已在服务器上（回复丢了的那次上传）。本机删了还没发出去的不取。
    // 认"同一版"用版本标签，不用 `modifiedAt`：两台在同一版上各改一次、钟都比它慢时都记成它 + 1，一台的那版被删后另一台的重建上去，时间戳一样、内容不同。
    return seen.sorted { $0.key.recordName < $1.key.recordName }.compactMap { id, seen in
      let refetched = through.map { id.recordName <= $0 } ?? false
      guard !refetching.contains(seen.table) || refetched, let fields = known[id.recordName] else { return id }
      return local.contains(id.recordName) && RecordMapper.decodeSystemFields(fields)?.recordChangeTag != seen.tag ? id : nil
    }
  }
}
