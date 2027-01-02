import CloudKit
import CueStore
import Foundation
import Synchronization
import Testing

@testable import CueSync

@Suite struct AccountCheckTests {
  let fixture = try! Fixture()
  let cloud = ScriptedCloud()
  let accountChanges = NotificationCenter()
  var store: CueStore { fixture.store }

  @Test func 账号变了认清之前不传_途中又变就另认_旧答复不算() async throws {
    let sync = try await connected()
    let stale = Promise<Void>()
    await cloud.script(name: { n in
      guard n == 1 else { return "B" }
      try await stale.value()
      return "simulated"
    })
    changeAccount()
    try await eventually("在认") { await cloud.nameCalls == 1 }
    let first = try #require(await sync.running?.checking)
    let card = try await store.createCard(body: "认清之前记的")
    #expect(await !sync.send(recordNames: [name(card)]))

    changeAccount()
    try await eventually("另认出是另一个账号") { await sync.coordinator.status == .needsDecision(.accountSwitched) }
    stale.resolve(.success(()))
    _ = await first.value
    #expect(await sync.coordinator.status == .needsDecision(.accountSwitched))
    #expect(await !cloud.inner.saved.contains(name(card)))
    await sync.stop()
  }

  @Test func 后一次认不清时_先发出的那次晚到的成功不放开() async throws {
    let sync = try await connected()
    let late = Promise<Void>()
    await cloud.script(name: { n in
      guard n == 1 else { throw URLError(.notConnectedToInternet) }
      try await late.value()
      return "simulated"
    })
    changeAccount()
    try await eventually("第一次在认") { await cloud.nameCalls == 1 }
    let first = try #require(await sync.running?.checking)
    changeAccount()
    try await eventually("第二次认不清") { await sync.coordinator.state.status == .accountUnconfirmed }
    late.resolve(.success(()))
    _ = await first.value

    let card = try await store.createCard(body: "认不清时记的")
    #expect(await !sync.send(recordNames: [name(card)]))
    #expect(await sync.coordinator.state.status == .accountUnconfirmed)
    await sync.stop()
  }

  @Test func 比对本地账号时又变回原账号_按后一次的结论() async throws {
    let sync = try await connected()
    let answered = Promise<Void>()
    await cloud.script(name: { n in
      guard n == 1 else { return "simulated" }
      try await answered.value()
      return "B"
    })
    changeAccount()
    try await eventually("第一次在认名字") { await cloud.nameCalls == 1 }
    let hold = StoreHold()
    let blocker = Task.detached { [store] in await store.occupy(hold) }
    try await eventually("资料库被占住") { hold.holding.load(ordering: .relaxed) }
    answered.resolve(.success(()))
    await quietPeriod(.milliseconds(200))
    changeAccount()
    try await eventually("第二次认完名字") { await cloud.nameCalls == 2 }
    await quietPeriod(.milliseconds(200))
    hold.busy.store(false, ordering: .relaxed)
    await blocker.value

    try await eventually("放开") { await sync.coordinator.canSync }
    let card = try await store.createCard(body: "变回原账号之后记的")
    #expect(await sync.send(recordNames: [name(card)]))
    #expect(await sync.coordinator.status != .needsDecision(.accountSwitched))
    await sync.stop()
  }

  @Test func 定时再认在路上时停下_等它收尾_再开始照常连上() async throws {
    let sync = try await connected()
    await cloud.script(status: { _ in .temporarilyUnavailable })
    changeAccount()
    try await eventually("认不清、等再认") { await sync.coordinator.state.status == .accountUnavailable }
    let hung = Promise<Void>()
    await cloud.script(status: { _ in
      try await hung.value()
      return .available
    })
    try await eventually("到点再认，请求挂住") { await cloud.inFlight == 1 }

    await sync.stop()
    try await eventually("挂着的请求被取消") { await cloud.inFlight == 0 }
    hung.resolve(.success(()))
    await cloud.script()
    await sync.start()
    let card = try await store.createCard(body: "再开始之后记的")
    #expect(await sync.send(recordNames: [name(card)]))
    await sync.stop()
  }

  @Test func 认不了账号时网络回来_当场再认() async throws {
    await cloud.script(status: { _ in throw URLError(.notConnectedToInternet) })
    let sync = make()
    await sync.start()
    for _ in 0..<8 { await sync.recheckNow() }
    await cloud.script()

    NetworkReturns.simulateReturn()
    try await eventually("网络回来就再认、连上") { try await sync.syncNow() != .incomplete }
    await sync.stop()
  }

  /// 「区不在」那一处（`zoneMissing`）要读写资料库，会让出去：这当中别处已停下的（核对账号认出换了账号、拉到更高的门槛）不盖掉，停下的原因才是真因
  /// （换账号那一种：`SyncWiringTests.换了iCloud账号_停下等你决定` 在 CI 上红过）。
  /// 先后用占住资料库定：拉取碰到区不在时资料库被占，「区不在」停在读令牌；这当中拉到更高的门槛（`meet` 不碰资料库，当场停下）；放开后「区不在」走完。
  /// 不用核对账号来造：它也要排资料库，排没排上从外面看不见，只能等一段时间赌它排上了，机器忙时造不出、不带修法也绿。
  @Test func 区不在的结论落下之前别处已停下_不盖掉停下的原因() async throws {
    let sync = try await connected()
    let card = try await store.createCard(body: "区没了之前记的")
    #expect(await sync.send(recordNames: [name(card)]))
    // 先拉过一次、有了令牌：没有令牌的那一拉先核对区的生日（`confirmZone`），资料库占着就停在那里，走不到「区不在」
    #expect(try await sync.syncNow().caughtUp)
    let reply = Promise<Void>()
    await cloud.script(pull: { _ in try await reply.value() })
    await cloud.inner.deleteZone()
    let pulling = Task { try await sync.syncNow() }
    try await eventually("拉取发出") { await cloud.pullCalls == 1 }

    let hold = StoreHold()
    let blocker = Task.detached { [store] in await store.occupy(hold) }
    try await eventually("资料库被占住") { hold.holding.load(ordering: .relaxed) }
    reply.resolve(.success(()))
    try await eventually("区不在那一处在等资料库") { await sync.coordinator.zoneCheck.epoch == 1 }
    let higher = CKRecord(recordType: PeerFloor.recordType, recordID: PeerFloor(zoneID: CloudSync.zoneID).id)
    higher[PeerFloor.field] = (CueStore.supportedSchemaVersions.upperBound + 1) as NSNumber
    await #expect(throws: SyncPaused.self) { try await sync.coordinator.meet([higher]) }
    hold.busy.store(false, ordering: .relaxed)
    await blocker.value

    _ = try await pulling.value
    let status = await sync.coordinator.status
    #expect(status == .outdated)
    await sync.stop()
  }

  @Test func 换了账号又登回原来的_不用重启就接着同步() async throws {
    let sync = try await connected()
    await cloud.script(name: { _ in "B" })
    changeAccount()
    try await eventually("停下等你决定") { await sync.coordinator.status == .needsDecision(.accountSwitched) }
    let card = try await store.createCard(body: "停着时记的")

    await cloud.script()
    changeAccount()
    try await eventually("登回来就传出") { await cloud.inner.saved.contains(name(card)) }
    try await eventually("回到已同步") { await sync.coordinator.state.status == .idle }
    await sync.stop()
  }

  /// 系统已换到 B、通知还没到时发出的上传与拉取落在 B，登回原来的之后答复才到：不能记到原账号头上。
  @Test func 落到另一个账号的上传与拉取_登回来后答复才到_没传过的照样传给原账号_别人的不并进本机() async throws {
    let sync = try await connected()
    #expect(try await sync.syncNow().caughtUp)
    await sync.push()
    await cloud.inner.signIn("B")
    let other = try Fixture(host: "other")
    let theirs = CloudSync(store: other.store) { [cloud] in cloud.inner }
    await theirs.start()
    let foreign = try await other.store.createCard(body: "B 的")
    #expect(await theirs.send(recordNames: [name(foreign)]))
    await theirs.stop()

    let replies = Latch()
    await cloud.script(reply: { await replies.wait() })
    let pulling = Task { try await sync.syncNow() }
    try await eventually("拉到 B 的，答复在路上") { await cloud.pullCalls >= 1 }
    let card = try await store.createCard(body: "没传过的")
    try await eventually("落进 B，答复在路上") { await cloud.inner.saved.contains(name(card)) }
    changeAccount()
    try await eventually("停下等你决定") { await sync.coordinator.status == .needsDecision(.accountSwitched) }
    await cloud.inner.signIn("simulated")
    changeAccount()
    try await eventually("登回来") { await sync.coordinator.canSync }
    replies.open()
    _ = await pulling.result

    #expect(try await sync.syncNow().caughtUp)
    #expect(try await store.card(foreign.id) == nil, "B 的内容并进了本机")
    try await eventually("传给原账号") { try await cloud.inner.records([sync.coordinator.recordID(name(card))]).count == 1 }
    await sync.stop()
  }

  @Test func 系统说账号变了_认好还是原来的_当场拉一次() async throws {
    let sync = try await connected()
    #expect(try await sync.syncNow().caughtUp)
    await cloud.script()
    changeAccount()
    try await eventually("没人再叫也拉了") { await cloud.pullCalls >= 1 }
    await sync.stop()
  }

  /// 账号登着、请求却一直回没登录：再认一次说能用，不能就此当场再拉（又回同样的错，没完没了），按退避隔开；这期间如实说 iCloud 不可用，好了自己恢复。
  @Test func 登着而请求一直回没登录_按退避再试不连着打_好了自己恢复() async throws {
    let sync = try await connected()
    let card = try await store.createCard(body: "先传完，之后没有要传的")
    #expect(await sync.send(recordNames: [name(card)]))
    await cloud.script(pull: { _ in throw CKError(.notAuthenticated) })
    await #expect(throws: CKError.self) { try await sync.syncNow() }
    try await eventually("再认过一次") { await cloud.statusCalls >= 1 }
    await quietPeriod(.seconds(2.5))
    let (pulls, checks) = (await cloud.pullCalls, await cloud.statusCalls)
    #expect(pulls <= 3, "拉了 \(pulls) 次")
    #expect(checks <= pulls, "认了 \(checks) 次")
    #expect(await sync.coordinator.state.status == .accountUnconfirmed)

    await cloud.script()
    try await eventually("没人再叫也自己恢复") { await sync.coordinator.state.status == .idle }
    await sync.stop()
  }

  /// 只收不发的设备：每次短暂失效都自己恢复，恢复过就从头数退避，不越等越久。
  @Test(arguments: [CKError.Code.notAuthenticated, .accountTemporarilyUnavailable])
  func 拉取几次短暂碰到账号不可用_没人再叫也自己恢复_不越等越久(code: CKError.Code) async throws {
    let sync = try await connected()
    await sync.push()
    for round in 1...3 {
      await cloud.script(pull: { n in if n == 1 { throw CKError(code) } })
      await #expect(throws: CKError.self) { try await sync.syncNow() }
      let retry = try #require(await sync.parts?.puller.retry)
      #expect(retry.at - .now <= .seconds(2), "第 \(round) 次")
      try await eventually("自己恢复") { await sync.coordinator.state.status == .idle }
    }
    await sync.stop()
  }

  @Test func 上传一直碰到账号不可用而拉取一直成功_上传照样越隔越久() async throws {
    let sync = try await connected()
    await sync.push()
    let uploads = Mutex(0)
    await cloud.inner.inject(pageSize: .max) { request in
      guard case .upload = request else { return nil }
      uploads.withLock { $0 += 1 }
      return .refused(CKError(.accountTemporarilyUnavailable))
    }
    _ = try await store.createCard(body: "一直传不上")
    for _ in 0..<20 {
      await quietPeriod(.seconds(1))
      _ = try? await sync.syncNow()
    }
    let count = uploads.withLock { $0 }
    #expect((2...7).contains(count), "20 秒传了 \(count) 次")
    await sync.stop()
  }

  @Test func 上传一直回没登录_你重新验证了账号_当场传出不等剩下的退避() async throws {
    let sync = try await connected()
    await sync.push()
    await cloud.inner.inject(pageSize: .max) { request in if case .upload = request { .refused(CKError(.notAuthenticated)) } else { nil } }
    for _ in 0..<10 { await sync.coordinator.advanceBackoff() }
    let card = try await store.createCard(body: "验证之前记的")
    try await eventually("因请求失败再认过一次") { await cloud.nameCalls == 1 }
    #expect(await !sync.coordinator.admits(.upload(urgent: true)), "仍按住")

    await cloud.inner.inject(pageSize: .max) { _ in nil }
    let began = ContinuousClock.now
    changeAccount()
    try await eventually("传出") { await cloud.inner.saved.contains(name(card)) }
    #expect(ContinuousClock.now - began < .seconds(100), "剩下的退避至少 150 秒")
    await sync.stop()
  }

  @Test func 重新验证后还在认_旧的拉取失败晚到另起一次认_上传照样当场放行() async throws {
    let sync = try await connected()
    #expect(try await sync.syncNow().caughtUp)
    await sync.push()
    await cloud.inner.inject(pageSize: .max) { request in if case .upload = request { .refused(CKError(.notAuthenticated)) } else { nil } }
    for _ in 0..<10 { await sync.coordinator.advanceBackoff() }
    let card = try await store.createCard(body: "验证之前记的")
    try await eventually("按住，也因请求失败再认完了") {
      let checked = await cloud.nameCalls >= 1, checking = await sync.running?.checking != nil
      return await !sync.coordinator.admits(.upload(urgent: true)) && checked && !checking
    }
    await cloud.inner.inject(pageSize: .max) { _ in nil }

    let late = Latch(), answered = Promise<Void>()
    await cloud.script(
      name: { n in
        if n == 1 { try await answered.value() }
        return "simulated"
      }, pull: { _ in
        await late.wait()
        throw CKError(.notAuthenticated)
      })
    let pulling = Task { try await sync.syncNow() }
    try await eventually("在拉") { await cloud.pullCalls >= 1 }
    let began = ContinuousClock.now
    changeAccount()
    try await eventually("在认") { await cloud.nameCalls == 1 }
    late.open()
    _ = await pulling.result
    try await eventually("另起了一次认") { await cloud.nameCalls == 2 }
    answered.resolve(.success(()))
    await cloud.script()
    try await eventually("传出") { await cloud.inner.saved.contains(name(card)) }
    #expect(ContinuousClock.now - began < .seconds(100), "剩下的退避至少 150 秒")
    await sync.stop()
  }

  @Test func 停在要你决定时_立即同步不再认账号() async throws {
    await rememberAccount()
    await cloud.script(name: { _ in "B" })
    let sync = make()
    await sync.start()
    #expect(await sync.coordinator.status == .needsDecision(.accountSwitched))
    for _ in 0..<5 { #expect(try await sync.syncNow() == .incomplete) }
    #expect(await cloud.statusCalls == 1)
    await sync.stop()
  }

  /// 不等请求到时限（`RequestLimits.request`）：iOS 后台刷新到期就取消它。
  @Test func 认账号没有回音时取消立即同步_当场返回() async throws {
    await cloud.script(status: { _ in
      try await Task.sleep(for: .seconds(3600))
      return .available
    })
    let sync = make()
    let starting = Task { await sync.start() }
    try await eventually("在认") { await cloud.statusCalls == 1 }
    let pulling = Task { try await sync.syncNow() }
    await quietPeriod(.milliseconds(100))
    let began = ContinuousClock.now
    pulling.cancel()
    _ = await pulling.result
    #expect(ContinuousClock.now - began < RequestLimits.request / 3)
    await sync.stop()
    await starting.value
  }

  private func connected() async throws -> CloudSync {
    await rememberAccount()
    let sync = make()
    await sync.start()
    #expect(await sync.connected)
    await cloud.script()
    return sync
  }

  private func rememberAccount() async {
    let first = make()
    await first.start()
    await first.stop()
  }

  private func changeAccount() { accountChanges.post(name: .CKAccountChanged, object: nil) }

  private func make() -> CloudSync { CloudSync(store: store, accountChanges: accountChanges) { [cloud] in cloud } }

  private func name(_ card: Card) -> String { card.id.uuidString.lowercased() }
}

extension SyncCoordinator {
  fileprivate func advanceBackoff() { _ = backoff.next() }
}

extension CloudSync {
  fileprivate func recheckNow() async {
    guard let generation = running?.generation else { return }
    recheck(generation)
    _ = await running?.checking?.value
  }
}

/// 打开之前都等着，几路请求一起等也行（`Promise` 只容一个）；被取消就不等了。
private final class Latch: Sendable {
  private let opened = Atomic(false)
  func open() { opened.store(true, ordering: .relaxed) }
  func wait() async {
    while !opened.load(ordering: .relaxed), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
  }
}

final class StoreHold: Sendable {
  let busy = Atomic(true), holding = Atomic(false)
}

extension CueStore {
  fileprivate func occupy(_ hold: StoreHold) {
    hold.holding.store(true, ordering: .relaxed)
    while hold.busy.load(ordering: .relaxed) { usleep(1000) }
  }
}

actor ScriptedCloud: SimulatedCloudWrapper {
  let inner: SimulatedCloud
  private(set) var statusCalls = 0
  private(set) var nameCalls = 0
  private(set) var inFlight = 0
  private(set) var pullCalls = 0
  private var status: (@Sendable (Int) async throws -> CKAccountStatus)?
  private var name: (@Sendable (Int) async throws -> String)?
  /// 拉取的请求（拉变更、按名取记录）先过它（第几次），过了照替身回
  private var pull: (@Sendable (Int) async throws -> Void)?
  /// 上传与拉变更在服务器上落定之后、答复回来之前过它
  private var reply: (@Sendable () async -> Void)?

  init() {
    let floor = CKRecord(recordType: PeerFloor.recordType, recordID: PeerFloor(zoneID: CloudSync.zoneID).id)
    floor[PeerFloor.field] = CueStore.peerFloor as NSNumber
    inner = SimulatedCloud([floor])
  }

  func script(
    status: (@Sendable (Int) async throws -> CKAccountStatus)? = nil, name: (@Sendable (Int) async throws -> String)? = nil,
    pull: (@Sendable (Int) async throws -> Void)? = nil, reply: (@Sendable () async -> Void)? = nil
  ) {
    (self.status, self.name, self.pull, self.reply, statusCalls, nameCalls, pullCalls) = (status, name, pull, reply, 0, 0, 0)
  }

  func accountStatus() async throws -> CKAccountStatus {
    statusCalls += 1
    inFlight += 1
    defer { inFlight -= 1 }
    guard let status else { return await inner.accountStatus() }
    return try await status(statusCalls)
  }

  func accountName() async throws -> String {
    nameCalls += 1
    guard let name else { return await inner.accountName() }
    return try await name(nameCalls)
  }

  func changes(since token: Data?, keys: [String]) async throws -> ZoneChangeBatch {
    try await pulling()
    let batch = try await inner.changes(since: token, keys: keys)
    await reply?()
    return batch
  }
  func upload(saving: [CKRecord], deleting: [CKRecord.ID]) async throws -> SentRecords {
    let sent = await inner.upload(saving: saving, deleting: deleting)
    await reply?()
    return sent
  }
  func records(_ ids: [CKRecord.ID], keys: [String]) async throws -> [CKRecord] {
    try await pulling()
    return try await inner.records(ids, keys: keys)
  }
  private func pulling() async throws {
    pullCalls += 1
    try await pull?(pullCalls)
  }
}
