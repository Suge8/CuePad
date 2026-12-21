import CloudKit
import CueStore
import Foundation
import Testing

@testable import CueSync

/// 新旧两版同时在用：新版给已有的表加了一列（cards.archivedAt）、加了一张表（cueLines），旧版的手机拉的是自己认得的字段，升级之后不该丢掉 Mac 写的新内容。
@Suite struct VersionMixTests {
  let mac: Rig
  let phone: Rig
  let cloud = SimulatedCloud()
  static let newColumn = "archivedAt"
  static let newTable = Table.cueLines

  init() throws {
    mac = try Rig()
    phone = try Rig(host: nil)
  }

  /// `oldBuildRecordedItsFields`：旧版已会记下拉取时认得的字段；为假时是更早的版本，什么也没记，只留着令牌。
  @Test(arguments: [true, false]) func anOldPhoneThatUpdatesKeepsAndCatchesUpWhatTheNewerMacWrote(oldBuildRecordedItsFields: Bool) async throws {
    let card = try await mac.store.createCard(body: "两台都有")
    try await push(mac)
    try await pull(phone)

    try await mac.store.archive(card.id)
    let archived = try #require(try await mac.store.card(card.id)?.archivedAt)
    let line = try await mac.store.noteCueLine("发布前先跑检查", source: .you)
    try await push(mac)
    try await pull(phone, as: OldBuild(cloud: cloud))
    #expect(try await phone.store.card(card.id)?.archivedAt == nil)
    #expect(try await phone.store.cueLines([line.id]).isEmpty)

    // 升级：迁移只给本机加空列，令牌与已拉到的记录原样留着。
    let oldFields = SyncCoordinator.syncedFields.filter { !$0.hasPrefix("\(Self.newTable.rawValue).") && $0 != "cards.\(Self.newColumn)" }
    try await phone.store.setSyncState(SyncCoordinator.pulledFieldsKey, oldBuildRecordedItsFields ? SyncCoordinator.encode(oldFields) : nil)

    try await phone.store.updateCard(card.id) { $0.body = "手机升级后先改了一次" }
    try await push(phone)
    try await pull(mac)
    #expect(try await mac.store.card(card.id)?.archivedAt == archived)

    try await phone.store.updateCard(card.id) { $0.body = "又改了一次，还没发出去就拉了" }
    try await pull(phone)
    #expect(try await phone.store.card(card.id)?.archivedAt == archived)
    #expect(try await phone.store.cueLines([line.id]).map(\.text) == ["发布前先跑检查"])
    try await push(phone)
    try await pull(mac)
    let seen = try #require(try await mac.store.card(card.id))
    #expect(seen.body == "又改了一次，还没发出去就拉了" && seen.archivedAt == archived)
  }

  /// 旧版离线时改了一张、删了一张，都没发出去；升级后第一件事是拉取（要补列，全区从头扫一遍）。
  @Test(arguments: [true, false]) func offlineEditsAndDeletesFromTheOldBuildSurviveTheCatchUpAfterUpdating(oldBuildRecordedItsFields: Bool) async throws {
    let edited = try await mac.store.createCard(body: "手机离线时改")
    let deleted = try await mac.store.createCard(body: "手机离线时删")
    try await push(mac)
    try await pull(phone)

    try await mac.store.archive(edited.id)
    let archived = try #require(try await mac.store.card(edited.id)?.archivedAt)
    try await push(mac)
    try await pull(phone, as: OldBuild(cloud: cloud))
    try await phone.store.updateCard(edited.id) { $0.body = "手机离线时改过了" }
    try await phone.store.purgeCard(deleted.id)

    let oldFields = SyncCoordinator.syncedFields.filter { !$0.hasPrefix("\(Self.newTable.rawValue).") && $0 != "cards.\(Self.newColumn)" }
    try await phone.store.setSyncState(SyncCoordinator.pulledFieldsKey, oldBuildRecordedItsFields ? SyncCoordinator.encode(oldFields) : nil)
    try await pull(phone)

    #expect(try await phone.store.card(deleted.id) == nil)
    let kept = try #require(try await phone.store.card(edited.id))
    #expect(kept.body == "手机离线时改过了" && kept.archivedAt == archived)

    try await push(phone)
    #expect(try await cloud.records([phone.recordID(deleted.id)]).isEmpty)
    try await pull(mac)
    #expect(try await mac.store.card(deleted.id) == nil)
    let seen = try #require(try await mac.store.card(edited.id))
    #expect(seen.body == "手机离线时改过了" && seen.archivedAt == archived)
    try await pull(phone)
    #expect(try await phone.store.card(deleted.id) == nil)
  }

  /// 更早的版本（没记过拉取时认得的字段）升级后，全区要从头扫一遍。手机上每次只开几秒、只够扫一页就被切走：
  /// 一次次接着往下扫，不从头来，几成也接着上次的数；每次打开先拉到 Mac 刚写的，不排在扫描后面。
  @Test func aScanAfterUpdatingAdvancesEvenWhenEachOpeningLastsOnlyOnePage() async throws {
    try await aPhoneThatJustUpdated()

    var scanned: [Data?] = []
    var shown: [Double] = []
    var openings = 0
    while openings < 6 {
      openings += 1
      let latest = try await mac.store.createCard(body: "第 \(openings) 次打开前 Mac 新写的")
      try await push(mac)
      let known = try await phone.store.syncState(ZonePuller.tokenKey)
      let reopened = SyncCoordinator(store: phone.store, zoneID: testZone)
      let opening = Opening(cloud: cloud, pages: 2) { await reopened.state.catchUpProgress }
      let finished = await Result { try await ZonePuller(source: opening, coordinator: reopened).pullThroughScan(reopened) }
      #expect(try await phone.store.card(latest.id) != nil)
      scanned += await opening.requests.map(\.token).filter { $0 != known }
      shown += await opening.requests.compactMap(\.shown)
      if case .success = finished { break }
    }

    #expect(openings == 3)
    #expect(scanned.count == 3 && scanned.first == .some(nil) && Set(scanned).count == scanned.count)
    #expect(shown.count == 2 && shown == shown.sorted() && shown[0] > 0.3 && shown[1] < 1)
    #expect(try await phone.store.modifiedAts(in: .cards) == mac.store.modifiedAts(in: .cards))
    #expect(try await phone.reconcileDelta().saves.isEmpty)

    let after = Opening(cloud: cloud, pages: .max) { nil }
    try await ZonePuller(source: after, coordinator: SyncCoordinator(store: phone.store, zoneID: testZone)).pull()
    #expect(await after.requests.count == 1)
  }

  /// 停在 App 里不退出，升级后的扫描还要好多页才走完：每次拉取只扫一页就交回，其间 Mac 写的（回执、新消息）下一次拉取就到，
  /// 不排到扫完；补列不算在追积压，对话照常跟着最新。
  @Test func whatTheMacWritesDuringAScanAfterUpdatingArrivesWithoutWaitingForTheScan() async throws {
    try await aPhoneThatJustUpdated()
    let app = Opening(cloud: cloud, pages: .max) { nil }
    let puller = ZonePuller(source: app, coordinator: phone.coordinator)

    #expect(try await puller.pull().caughtUp)
    #expect(await app.requests.count == 2)
    #expect(await phone.coordinator.state.catchingUp == false)

    let receipt = try await mac.store.createCard(body: "扫描途中 Mac 写的")
    try await push(mac)
    try await puller.pull()
    #expect(try await phone.store.card(receipt.id) != nil)
    #expect(try await phone.coordinator.scanInProgress() != nil)

    try await puller.pullThroughScan(phone.coordinator)
    #expect(try await phone.store.modifiedAts(in: .cards) == mac.store.modifiedAts(in: .cards))
  }

  /// 两台同步好 250 张卡，手机从没记过拉取字段的旧版升上来；云一页给 100 条。
  private func aPhoneThatJustUpdated() async throws {
    for index in 0..<250 { _ = try await mac.store.createCard(body: "第 \(index) 张") }
    try await push(mac)
    try await pull(phone)
    try await phone.store.setSyncState(SyncCoordinator.pulledFieldsKey, nil)
    await cloud.inject(pageSize: 100) { _ in nil }
  }

  private func push(_ rig: Rig) async throws {
    for lane in Lane.allCases {
      let batch = try await rig.coordinator.nextBatch(lane, limit: .max)
      guard !batch.isEmpty else { continue }
      _ = await rig.coordinator.sent(await cloud.upload(saving: batch.saves, deleting: batch.deletes), for: batch)
    }
  }

  private func pull(_ rig: Rig, as source: (any ZoneChangeSource)? = nil) async throws {
    try await ZonePuller(source: source ?? cloud, coordinator: rig.coordinator).pull()
  }
}

/// 新列与新表之前的那一版看到的同步区：拉取只要自己认得的字段，认不出的记录类型跳过。
private struct OldBuild: ZoneChangeSource {
  let cloud: SimulatedCloud

  func changes(since token: Data?, keys: [String]) async throws -> ZoneChangeBatch {
    var batch = try await cloud.changes(since: token, keys: keys.filter { $0 != VersionMixTests.newColumn })
    batch.modifications = batch.modifications.filter { $0.recordType != VersionMixTests.newTable.rawValue }.map(Self.old)
    batch.deletions = batch.deletions.filter { $0.recordType != VersionMixTests.newTable.rawValue }
    return batch
  }

  func records(_ ids: [CKRecord.ID]) async throws -> [CKRecord] {
    try await cloud.records(ids).filter { $0.recordType != VersionMixTests.newTable.rawValue }.map(Self.old)
  }

  private static func old(_ record: CKRecord) -> CKRecord {
    let copy = record.copy() as! CKRecord
    copy[VersionMixTests.newColumn] = nil
    return copy
  }
}

/// 手机打开一次：取满 `pages` 页变更就被切走（下一个请求断掉）。记下每个请求从哪个令牌起、发出时界面上写着几成。
private actor Opening: ZoneChangeSource {
  struct Left: Error {}
  let cloud: SimulatedCloud
  let pages: Int
  let shown: @Sendable () async -> Double?
  private(set) var requests: [(token: Data?, shown: Double?)] = []

  init(cloud: SimulatedCloud, pages: Int, shown: @escaping @Sendable () async -> Double?) {
    self.cloud = cloud
    self.pages = pages
    self.shown = shown
  }

  func changes(since token: Data?, keys: [String]) async throws -> ZoneChangeBatch {
    if requests.count == pages { throw Left() }
    requests.append((token, await shown()))
    return try await cloud.changes(since: token, keys: keys)
  }

  func records(_ ids: [CKRecord.ID]) async throws -> [CKRecord] { try await cloud.records(ids) }
}
