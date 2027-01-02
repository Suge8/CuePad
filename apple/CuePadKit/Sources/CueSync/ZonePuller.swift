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
    let began = store.timing.now()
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
    // 先记下再说连上了：反过来，连上的那一瞬还没有这一次的结论
    if !pulled.scanning { await store.heardMacs(asOf: began) }
    await coordinator.succeeded()
    // 还有下一页：这一次先交回（等着它的推送回调、界面都有时限），叫一声让同步接着拉（`CloudSync` 听着）。出错、被按住的由 `due` 接着
    if pulled.scanning || pulled.filling { coordinator.pageOwed.yield(()) }
    if pulled.scanning { return .catchingUp }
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

  /// 一次拉取做了什么。`scanning`：全区扫描还没走完；`filling`：升级后还有表没补完列。
  private struct Pulled {
    var changed = false
    var scanning = false
    var filling = false
  }

  /// 一次拉取：有令牌的先从它起把新变更拉到头，再把欠着的补列往前走一页（`fillPage`）；没有令牌的（新设备、令牌作废）全区扫描往前走一页（`scanPage`）。
  /// 一页就让一次，不一口气走到头：占着这条路的话，别台刚写的（对方的回执、新消息）排在它后面到不了，等这次拉取的推送回调也拖过系统给的时限。
  private func drain() async throws -> Pulled {
    var pulled = Pulled()
    do {
      if let token = try await coordinator.token() {
        let followed = try await follow(token), filled = try await fillPage()
        pulled.changed = followed || filled
      } else {
        await coordinator.setCatchingUp(true)
        pulled.changed = try await scanPage()
      }
      pulled.changed = try await retryUnapplied() || pulled.changed
      pulled.scanning = try await coordinator.token() == nil
      pulled.filling = try await coordinator.fillInProgress() != nil
    } catch {
      await coordinator.pullEnded(scanning: false)
      throw error
    }
    await coordinator.pullEnded(scanning: pulled.scanning)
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

  /// 升级后补列往前走一页（`SyncCoordinator.fillInProgress`），交回落没落什么。
  /// 本来就有的表，本机记着每条的名字，按名字取；整张表都是这一版才有的，本机一个名字也没有，按类型查。
  /// 不都按类型查：查询的索引比写入晚（开发环境 2026-12-30 实测 1.3 到 2.6 秒，写完马上查 20 次漏 18 次；按名字取没有这一截），刚拉到的可能不在里面，
  /// 漏了的那条新列一直空着，之后一改就把别台写的清掉。新表不怕这一截：旧版跳过它们之后退出、换上新版、重新连上，隔的比它久。
  /// 按名字的只取缺的那几列：一张表几千条，多半这几列都空着，取整条的话一条条原样又来一遍（4557 条会话 8.3 MB）。
  /// 取到的比本机记着的新的那几条，接着取整条照平常落，落了这一页才算补过：留给下一次拉取的话，这张表记成补完之后它才到，
  /// 本机正好也改着它、又胜出时，那几列就被当成他清空的传上去，盖掉别台早先写的。
  /// 断在哪都不漏：走到哪（`filled`）在一页落完之后才存，没存上的下次重取这一页，补过的再补一遍不变；其间新到的变更本来就带着这几列。
  /// 否决从头扫一遍全区：删过的记录照样占着页，一个用了三个月的区扫了 22 分钟、7400 个请求、132 MB，要补的是 2 条。
  private func fillPage() async throws -> Bool {
    guard let fill = try await coordinator.fillInProgress() else { return false }
    var next: Data?
    var changed = false
    if fill.isNew {
      do {
        changed = try await !take {
          let page = try await self.source.records(of: fill.table.rawValue, after: fill.after)
          next = page.next
          return page.records
        }.isEmpty
      } catch let error as CKError where fill.after != nil && SyncFault(error) == .rejected {
        // 游标能放多久 Apple 没写：存下的那个不认了，这张表从头一页再来
        try await coordinator.restartFill()
        throw error
      }
    } else {
      let names = try await store.recordNames(of: fill.table, after: fill.after.map { String(decoding: $0, as: UTF8.self) }, limit: CloudKitLimits.recordsPerRequest)
      if !names.isEmpty {
        try await admitted()
        let records = try await source.records(names.map(coordinator.recordID), keys: fill.missing)
        try live()
        _ = try await fetch(try await coordinator.fill(records))
        changed = !records.isEmpty
      }
      if names.count == CloudKitLimits.recordsPerRequest { next = names.last.map { Data($0.utf8) } }
    }
    try live()
    try await coordinator.filled(fill, next: next)
    if next == nil { SyncCoordinator.syncLog.notice("升级后补列：\(fill.table.rawValue, privacy: .public) 补完") }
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
  /// 一万多条要连续几十个请求，手机上一次前台走不完就永远卡在那里。交回落没落什么。
  private func scanPage() async throws -> Bool {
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
    guard !page.moreComing else { return changed }
    try await confirmZone()
    changed = try await coordinator.finishScan(at: page.token) || changed
    SyncCoordinator.syncLog.notice("全区扫完：共 \(place.landed, privacy: .public) 条")
    return changed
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
      fetched += try await take { try await self.source.records(ids) }
    }
    return fetched
  }

  /// 发一个取记录的请求，取回的落库，交回落了的。
  private func take(_ request: () async throws -> [CKRecord]) async throws -> [CKRecord] {
    let since = await coordinator.beginPullRequest()
    try await admitted()
    let records = try await fresh(try await request(), since: since)
    try live()
    try await coordinator.pulled(records, [])
    return records
  }
}
