import CloudKit
import CueStore
import Foundation
import Testing

@testable import CueSync

@Suite struct ZonePullerTests {
  let rig = try! Rig()
  var store: CueStore { rig.store }

  private func page(_ token: String, _ records: [CKRecord] = [], more: Bool = false) -> Result<ZoneChangeBatch, any Error> {
    .success(ZoneChangeBatch(modifications: records, deletions: [], token: Data(token.utf8), moreComing: more))
  }

  @Test func theFirstPullScansTheWholeZoneAndLaterPullsStartWhereItEnded() async throws {
    let same = try await store.createCard(body: "已同步")
    let stale = try await store.createCard(body: "本机旧版")
    try await rig.simulatePush()
    let sameOnServer = try #require(try await rig.coordinator.record(for: rig.recordID(same.id)))
    let home = try #require(try await rig.coordinator.record(for: rig.recordID(Project.defaultID)))
    let newer = remoteRecord(.cards, id: stale.id, cardFields(body: "别处改过", modifiedAt: 9_000_000_000_000)).stamped()
    let fresh = remoteRecord(.cards, cardFields(body: "别处新建", modifiedAt: 2_000)).stamped()
    let zone = FakeZone([page("v1", [home, sameOnServer, newer], more: true), page("t1", [fresh]), page("t2")])
    let puller = ZonePuller(source: zone, coordinator: rig.coordinator)
    #expect(await rig.coordinator.state.reconciled == false)

    #expect(try await puller.pull() == .catchingUp)
    #expect(await zone.calls.count == 1)
    #expect(await rig.coordinator.state.reconciled == false)
    try await puller.pull()

    #expect(await zone.calls.map(\.token) == [nil, Data("v1".utf8)])
    #expect(await zone.calls.allSatisfy { Set($0.keys ?? []).contains("body") && !Set($0.keys ?? []).contains("file") })
    #expect(Set(try await store.cards(in: Project.defaultID).map(\.body)) == ["已同步", "别处改过", "别处新建"])
    #expect(try await store.syncState(ZonePuller.tokenKey) == Data("t1".utf8))
    #expect(await rig.coordinator.state.reconciled)

    try await puller.pull()

    #expect(await zone.calls.last?.token == Data("t1".utf8))
    #expect(try await store.syncState(ZonePuller.tokenKey) == Data("t2".utf8))
  }

  /// 扫到一半断了（切到后台、断网），下次接着扫：没扫完之前不删，扫完时前后两段都没扫到的才是别处删了的。
  @Test func recordsPushedBeforeButGoneFromTheServerAreDeletedOnceAnInterruptedScanEndsAndUnpushedOnesKept() async throws {
    let kept = try await store.createCard(body: "还在")
    let goneElsewhere = try await store.createCard(body: "别处删了")
    try await rig.simulatePush()
    let unpushed = try await store.createCard(body: "本机新写的")
    let keptOnServer = try #require(try await rig.coordinator.record(for: rig.recordID(kept.id)))
    let home = try #require(try await rig.coordinator.record(for: rig.recordID(Project.defaultID)))

    let cut = FakeZone([page("v1", [home], more: true), .failure(CKError(.networkFailure))])
    let puller = ZonePuller(source: cut, coordinator: rig.coordinator)
    try await puller.pull()
    await #expect(throws: CKError.self) { try await puller.pull() }
    #expect(Set(try await store.cards(in: Project.defaultID).map(\.id)) == [kept.id, goneElsewhere.id, unpushed.id])

    let rest = FakeZone([page("t1", [keptOnServer])])
    try await ZonePuller(source: rest, coordinator: SyncCoordinator(store: store, zoneID: testZone)).pull()

    #expect(await rest.calls.map(\.token) == [Data("v1".utf8)])
    #expect(Set(try await store.cards(in: Project.defaultID).map(\.id)) == [kept.id, unpushed.id])
    #expect(!(try await rig.reconcileDelta().deletes.contains(rig.id(goneElsewhere.id))))
  }

  @Test func anExpiredTokenIsDroppedAndTheZoneIsScannedAgain() async throws {
    try await store.setSyncState(ZonePuller.tokenKey, Data("old".utf8))
    try await store.setSyncState(SyncCoordinator.pulledFieldsKey, SyncCoordinator.encode(SyncCoordinator.syncedFields))
    let fresh = remoteRecord(.cards, cardFields(body: "期间新建", modifiedAt: 2_000))
    let zone = FakeZone([.failure(CKError(.changeTokenExpired)), page("t1", [fresh])])

    try await ZonePuller(source: zone, coordinator: rig.coordinator).pull()

    #expect(await zone.calls.map(\.token) == [Data("old".utf8), nil])
    #expect(try await store.cards(in: Project.defaultID).map(\.body) == ["期间新建"])
    #expect(try await store.syncState(ZonePuller.tokenKey) == Data("t1".utf8))
  }

  @Test func aRecordDeletedWhileTheZoneWasBeingScannedIsDeletedHere() async throws {
    let card = try await store.createCard(body: "翻的途中在别处删了")
    try await rig.simulatePush()
    let onServer = try #require(try await rig.coordinator.record(for: rig.recordID(card.id)))
    let deleted = ZoneChangeBatch(modifications: [], deletions: [(onServer.recordID, "cards")], token: Data("t1".utf8), moreComing: false)
    let zone = FakeZone([page("v1", [onServer], more: true), .success(deleted)])

    try await ZonePuller(source: zone, coordinator: rig.coordinator).pullThroughScan(rig.coordinator)

    #expect(try await store.cards(in: Project.defaultID).isEmpty)
  }

  /// 从没同步过的一台头一次连上：拉取问得早，「区不在」的回复在路上慢，上传那一路建好区、传了第一批它才到。
  /// 它说的是建区之前，照它认就成了「有设备删除了全部数据」，还问你要不要清空本机。
  /// `beaten`：另一台也头一次连上，抢先建好了门槛。
  @Test(arguments: [false, true]) func 建区之前问的_迟到的区不在_不说成数据被删(beaten: Bool) async throws {
    let cloud = ContestedFloor(beaten: beaten), coordinator = rig.coordinator
    await cloud.inner.deleteZone()
    let card = rig.id(try await store.createCard(body: "没登录 iCloud 时写的").id)
    let sender = RecordSender(uploader: cloud, coordinator: coordinator) { try await PeerFloor(zoneID: testZone).settle(cloud, coordinator: coordinator) }
    let source = LateAnswer(cloud: cloud.inner) { #expect(await sender.send([card])) }

    #expect(try await ZonePuller(source: source, coordinator: coordinator).pull().caughtUp)

    #expect(await coordinator.needsDecision == nil)
    #expect(try await store.cards(in: Project.defaultID).map(\.body) == ["没登录 iCloud 时写的"])
  }

  /// 同步过的一台升级后要抬门槛，另一台抢先抬好了：区还是那个区，不能说成数据被删。
  @Test func 升级抬门槛被另一台抢先_不说成数据被删() async throws {
    let cloud = ContestedFloor(beaten: true), coordinator = rig.coordinator
    let old = CKRecord(recordType: PeerFloor.recordType, recordID: PeerFloor(zoneID: testZone).id)
    old[PeerFloor.field] = (CueStore.peerFloor - 1) as NSNumber
    await cloud.inner.put(old)
    #expect(try await ZonePuller(source: cloud, coordinator: coordinator).pull().caughtUp)

    let card = rig.id(try await store.createCard(body: "升级后写的").id)
    let sender = RecordSender(uploader: cloud, coordinator: coordinator) { try await PeerFloor(zoneID: testZone).settle(cloud, coordinator: coordinator) }

    #expect(await sender.send([card]))
    #expect(await coordinator.needsDecision == nil)
  }

  /// 新设备第一次同步，云端要好多页才给完：拉一次只扫一页就交回，剩下的同步自己接着拉完，不用再有人叫。
  @Test func aNewDeviceKeepsScanningOnItsOwnAfterTheFirstPullReturns() async throws {
    let cloud = SimulatedCloud()
    let mac = CloudSync(store: store) { cloud }
    await mac.start()
    try await mac.syncNow()
    var names = Set<String>()
    for index in 0..<12 { names.insert(rig.id(try await store.createCard(body: "第 \(index) 张").id)) }
    #expect(await mac.send(recordNames: names))
    await mac.stop()
    await cloud.inject(pageSize: 3) { _ in nil }

    let phone = try Fixture()
    let sync = CloudSync(store: phone.store) { cloud }
    await sync.start()
    #expect(try await sync.syncNow() == .catchingUp)
    try await eventually("剩下的自己扫完") { try await phone.store.cards(in: Project.defaultID).count == 12 }
    try await eventually("扫完算对上了") { try await sync.syncNow().caughtUp }
    await sync.stop()
  }

  @Test func aPageThatWasNotAppliedDoesNotMoveTheToken() async throws {
    let gate = AccountGate()
    await rig.coordinator.use(gate)
    _ = await rig.coordinator.account("user-a", from: gate.begin(closing: false))
    try await store.setSyncState(ZonePuller.tokenKey, Data("t0".utf8))
    try await store.setSyncState(SyncCoordinator.pulledFieldsKey, SyncCoordinator.encode(SyncCoordinator.syncedFields))
    let fresh = remoteRecord(.cards, cardFields(body: "别处新建", modifiedAt: 2_000))
    let zone = SwitchingZone(page: ZoneChangeBatch(modifications: [fresh], deletions: [], token: Data("t1".utf8), moreComing: false), coordinator: rig.coordinator, gate: gate)

    await #expect(throws: (any Error).self) { try await ZonePuller(source: zone, coordinator: rig.coordinator).pull() }

    #expect(try await store.syncState(ZonePuller.tokenKey) == Data("t0".utf8))
    #expect(try await store.cards(in: Project.defaultID).isEmpty)
  }

  @Test func concurrentPullsRunOneAfterAnother() async throws {
    try await store.setSyncState(ZonePuller.tokenKey, Data("0".utf8))
    try await store.setSyncState(SyncCoordinator.pulledFieldsKey, SyncCoordinator.encode(SyncCoordinator.syncedFields))
    let zone = CountingZone()
    let puller = ZonePuller(source: zone, coordinator: rig.coordinator)

    await withThrowingTaskGroup { group in
      for _ in 0..<4 { group.addTask { try await puller.pull() } }
    }

    #expect(await zone.mostAtOnce == 1)
    let tokens = await zone.tokens
    #expect(Set(tokens).count == tokens.count)
  }

  actor SwitchingZone: ZoneChangeSource {
    let page: ZoneChangeBatch
    let coordinator: SyncCoordinator
    let gate: AccountGate
    init(page: ZoneChangeBatch, coordinator: SyncCoordinator, gate: AccountGate) {
      self.page = page
      self.coordinator = coordinator
      self.gate = gate
    }
    func changes(since token: Data?, keys: [String]) async throws -> ZoneChangeBatch {
      _ = await coordinator.account("user-b", from: gate.begin(closing: false))
      return page
    }
    func records(_ ids: [CKRecord.ID]) async throws -> [CKRecord] { [] }
  }

  actor CountingZone: ZoneChangeSource {
    private var active = 0
    private(set) var mostAtOnce = 0
    private(set) var tokens: [String] = []
    func changes(since token: Data?, keys: [String]) async throws -> ZoneChangeBatch {
      active += 1
      mostAtOnce = max(mostAtOnce, active)
      let current = token.map { String(decoding: $0, as: UTF8.self) } ?? ""
      tokens.append(current)
      try await Task.sleep(for: .milliseconds(20))
      active -= 1
      return ZoneChangeBatch(modifications: [], deletions: [], token: Data(String((Int(current) ?? 0) + 1).utf8), moreComing: false)
    }
    func records(_ ids: [CKRecord.ID]) async throws -> [CKRecord] { [] }
  }
}

/// `beaten`：本机建门槛的那一刻，另一台的已经先到。
private actor ContestedFloor: SimulatedCloudWrapper {
  let inner = SimulatedCloud()
  private var beaten: Bool

  init(beaten: Bool) { self.beaten = beaten }

  func upload(saving: [CKRecord], deleting: [CKRecord.ID]) async throws -> SentRecords {
    if beaten, let floor = saving.first(where: { $0.recordType == PeerFloor.recordType }) {
      beaten = false
      await inner.put(try #require(floor.copy() as? CKRecord))
    }
    return await inner.upload(saving: saving, deleting: deleting)
  }
}

/// 头一次问门槛时，云端当场就答了，这份回答等 `meanwhile` 做完才到。
private actor LateAnswer: ZoneChangeSource {
  let cloud: SimulatedCloud
  private var meanwhile: (@Sendable () async -> Void)?

  init(cloud: SimulatedCloud, meanwhile: @escaping @Sendable () async -> Void) { (self.cloud, self.meanwhile) = (cloud, meanwhile) }

  func changes(since token: Data?, keys: [String]) async throws -> ZoneChangeBatch { try await cloud.changes(since: token, keys: keys) }

  func records(_ ids: [CKRecord.ID]) async throws -> [CKRecord] {
    let answer = await Result { try await cloud.records(ids) }
    await meanwhile.take()?()
    return try answer.get()
  }
}
