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
  /// 欠着一次拉取：每次开始就记上，拉成了才勾掉。没开着会话页的手机不按节奏拉，Mac 隔 30 秒才拉一次，所以没拉成的每种情形都有谁再叫（`due`）：
  /// - 请求失败（不管哪种毛病），或从没同步过的本机碰到区还没建：自己按退避排（`retryLater`）。
  /// - 被等待按住（`RetryHeld`）：自己排在放行的那一刻（`SyncCoordinator.serverOpens`）。
  /// - 账号闸门关着、拉到一半关上（`canSync`、`SyncPaused`）：不排，认好账号时的 `retryDue` 叫。
  /// - 停下等用户决定：决定之后是新的一代，这一个不再发。
  private var owed = false
  private var backoff = Backoff()
  /// `doubted`：请求说账号不可用才排的。为它再认的那次说能用不算好了（请求照样会回同样的错），认好也不提前拉（`due`）。
  private(set) var retry: (at: ContinuousClock.Instant, doubted: Bool, timer: Task<Void, Never>)?

  init(source: any ZoneChangeSource, coordinator: SyncCoordinator, generation: SyncGeneration = SyncGeneration()) {
    self.source = source
    self.coordinator = coordinator
    self.generation = generation
  }

  func stop() async {
    generation.end()
    retry?.timer.cancel()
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
    guard !generation.isOver else { return .incomplete }
    owed = true
    guard await coordinator.canSync else { return .incomplete }
    let pulled: Pulled
    do {
      do {
        pulled = try await drain()
      } catch let error as CKError where error.code == .changeTokenExpired {
        try live()
        try await coordinator.setToken(nil)
        pulled = try await drain()
      }
    } catch where generation.isOver {
      throw CancellationError()
    } catch let error as CKError where [.zoneNotFound, .userDeletedZone].contains(error.code) {
      if await coordinator.zoneMissing(deletedByUser: error.code == .userDeletedZone) { retryLater() }
      return .incomplete
    } catch is RetryHeld {
      retry(at: await coordinator.serverOpens ?? .now)
      return .incomplete
    } catch {
      if !(error is SyncPaused) {
        let fault = await coordinator.failed(error)
        if fault.isWait || fault.retryAfter != nil { await coordinator.hold(fault, waiting: true) }
        // 每排一次才再认一次：按节奏拉的，不每拉一次就认一次
        if retryLater(doubted: fault.accountDoubted), fault.accountDoubted { await coordinator.doubtAccount() }
      }
      throw error
    }
    try live()
    owed = false
    backoff.reset()
    retry?.timer.cancel()
    retry = nil
    await coordinator.succeeded()
    // 扫描还有下一页：这一次先交回（等着它的推送回调、界面都有时限），叫一声让同步接着拉（`CloudSync` 听着）。出错、被按住的由 `due` 接着
    if pulled.scanning != nil { coordinator.scanOwed.yield(()) }
    if pulled.scanning == .backlog { return .catchingUp }
    return pulled.changed ? .newData : .noData
  }

  /// 已排的不比这次的上限晚就不动：手机按节奏每几秒拉一次，每次失败都推后就总到不了点。没网时网络回来会叫（`networkReturned`），退避放长。
  /// 交回这次排没排。
  @discardableResult
  private func retryLater(doubted: Bool = false) -> Bool {
    let cap = NetworkReturns.isOnline ? Backoff.waitingCap : Backoff.longestCap
    if let retry, retry.at <= .now + cap { return false }
    retry(at: .now + backoff.next(cap: cap), doubted: doubted)
    return true
  }

  private func retry(at: ContinuousClock.Instant, doubted: Bool = false) {
    guard !generation.isOver else { return }
    retry?.timer.cancel()
    retry = (at, doubted, Task { [weak self] in
      guard (try? await Task.sleep(until: at, clock: .continuous)) != nil else { return }
      await self?.retryNow()
    })
  }

  private func retryNow() async {
    retry = nil
    await due()
  }

  func networkReturned() {
    backoff.reset()
    if owed { retry(at: .now) }
  }

  func due() async {
    guard owed, retry?.doubted != true else { return }
    _ = try? await pull()
  }

  private func admitted() async throws {
    try live()
    guard await coordinator.admits(.pull) else { throw RetryHeld() }
  }

  private func live() throws {
    if generation.isOver { throw CancellationError() }
  }

  /// 一次拉取做了什么。`scanning`：全区扫描还没走完时它是哪一种（`drain`），走完了、不欠时为 nil。
  private struct Pulled {
    var changed = false
    var scanning: Scan?
  }

  /// 全区扫描的两种。`backlog`：本机没有令牌（新设备、令牌作废），扫到的就是这台没见过的积压，扫完才算对上。
  /// `refill`：令牌还在、升级后补上次没拉到的列，新变更照常从令牌来，扫描是后台的杂活，不算在追积压。
  private enum Scan { case backlog, refill }

  /// 一次拉取：先从令牌起把新变更拉到头，再把欠着的全区扫描往前走一页（`scanPage`），就交回。
  /// 扫描一页就让一次，不一口气扫到头：扫完要几十上百个请求，占着这条路的话，别台刚写的（对方的回执、新消息）排在它后面到不了，
  /// 等这次拉取的推送回调也拖过系统给的时限。
  private func drain() async throws -> Pulled {
    var pulled = Pulled()
    do {
      let token = try await coordinator.token()
      if let token { pulled.changed = try await follow(token) }
      let unpulled = try await coordinator.unpulledColumns()
      if token == nil || !unpulled.isEmpty {
        let scan: Scan = token == nil ? .backlog : .refill
        if scan == .backlog { await coordinator.setCatchingUp(true) }
        let page = try await scanPage()
        pulled.changed = pulled.changed || page.changed
        if page.more { pulled.scanning = scan }
      }
      pulled.changed = try await retryUnapplied() || pulled.changed
    } catch {
      await coordinator.pullEnded(catchingUp: false, scanning: false)
      throw error
    }
    await coordinator.pullEnded(catchingUp: pulled.scanning == .backlog, scanning: pulled.scanning != nil)
    return pulled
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

  /// 从令牌起一页页把新变更拉到头。没落库的页不挪令牌。
  private func follow(_ token: Data) async throws -> Bool {
    var token = token
    var changed = false
    var page: ZoneChangeBatch
    repeat {
      page = try await land(since: token)
      if page.moreComing { await coordinator.setCatchingUp(true) }
      changed = changed || !page.modifications.isEmpty || !page.deletions.isEmpty
      if page.token != token { try await coordinator.setToken(page.token) }
      token = page.token
    } while page.moreComing
    return changed
  }

  /// 取 `token` 之后的一页变更落库（平常拉取与全区扫描都走这里），交回这一页。
  /// `scanning`：认不出的记录类型跳过，不像平常拉取那样报成"更新的版本写的"（`applyFetched`）——全区里还留着早已下线的类型，从头扫每遍都会碰到。
  private func land(since token: Data?, scanning: Bool = false) async throws -> ZoneChangeBatch {
    let since = await coordinator.beginPullRequest()
    var page = try await changes(since: token, keys: Self.fieldsWithoutFiles)
    if scanning { page.modifications.removeAll { $0.recordType != PeerFloor.recordType && RecordMapper.table(named: $0.recordType) == nil } }
    try live()
    page.modifications = try await fresh(page.modifications, since: since)
    try await coordinator.pulled(page.modifications, page.deletions)
    try live()
    return page
  }

  /// 全区扫描往前走一页：不带令牌起拉，云端现有的每条记录连内容一页页都来一次，落库走平常拉取的那一条路。
  /// 走到哪每页存一次（`SyncCoordinator.ZoneScan`），打断了下次接着走；扫描用自己的令牌，不动平常拉取的那个。
  /// 开始前对一次区的生日（`confirmZone`）：区被删了重建过的不扫，等用户决定。扫完、照它删本机的之前再对一次：
  /// 途中才重建的，存下的令牌换来 changeTokenExpired、从头再来时对上，可第一页还没落（令牌还空着，断网、被杀后能停很久）时重建的没有令牌可作废，
  /// 接着扫到的是新区，本机推过的在那里都没有，会被当成别处删的删光。
  /// 否决先列出全区的名字与版本、再按记录名取不一样的：列名字那一遍没法存进度（列到的名字定了哪些本机记录该删，隔一次启动就不作数），
  /// 一万多条要连续几十个请求，手机上一次前台走不完就永远卡在那里。
  private func scanPage() async throws -> (changed: Bool, more: Bool) {
    var place: SyncCoordinator.ZoneScan
    if let reached = try await coordinator.scanInProgress() {
      place = reached
    } else {
      try await confirmZone()
      place = try await coordinator.beginScan()
      SyncCoordinator.syncLog.notice("全区扫描开始：本机记着 \(place.expected, privacy: .public) 条")
    }
    await coordinator.show(place)
    let page = try await land(since: place.token, scanning: true)
    place.token = page.token
    place.landed += page.modifications.count
    try await coordinator.scanned(page, place)
    var changed = !page.modifications.isEmpty || !page.deletions.isEmpty
    guard !page.moreComing else { return (changed, true) }
    try await confirmZone()
    changed = try await coordinator.finishScan(at: page.token) || changed
    SyncCoordinator.syncLog.notice("全区扫完：共 \(place.landed, privacy: .public) 条")
    return (changed, false)
  }

  private func confirmZone() async throws {
    try await admitted()
    try await coordinator.confirmZone { [self] in
      let floor = try await source.records([PeerFloor(zoneID: coordinator.zoneID).id])
      try await live()
      try await coordinator.meet(floor)
      return floor.first
    }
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
