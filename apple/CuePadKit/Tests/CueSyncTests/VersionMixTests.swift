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

  /// 旧版离线时改了一张、删了一张，都没发出去；升级后第一件事是拉取（要补列）。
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

  /// 手机上每次只开几秒、只够取一页就被切走：升级后补列一次次接着往下补，不从头来；每次打开先拉到 Mac 刚写的，不排在补列后面。
  @Test func fillingInAfterAnUpdateAdvancesEvenWhenEachOpeningLastsOnlyOnePage() async throws {
    try await macWritesWhatTheOldBuildMisses()
    try await pull(phone, as: OldBuild(cloud: cloud))
    try await updatePhone()

    var asked: [String] = []
    var openings = 0
    while openings < 8 {
      openings += 1
      let latest = try await mac.store.createCard(body: "第 \(openings) 次打开前 Mac 新写的")
      try await push(mac)
      let opening = Opening(cloud: cloud, limit: 2)
      let finished = await Result { try await self.pull(self.phone, as: opening) }
      #expect(try await phone.store.card(latest.id) != nil)
      asked += await opening.asked.filter { $0 != Opening.changes }
      if case .success = finished { break }
    }

    // 卡按名字两页（一页 400 条），新表按类型两页（云一页给 100 条）
    #expect(openings == 4 && asked.count == 4 && Set(asked).count == 4)
    try await phoneHasEverything()

    let after = Opening(cloud: cloud, limit: .max)
    try await pull(phone, as: after)
    #expect(await after.asked == [Opening.changes])
  }

  /// 停在 App 里不退出，升级后还要好几页才补完：每次拉取只补一页就交回，其间 Mac 写的（回执、新消息）下一次拉取就到，
  /// 不排到补完；补列不算在追积压，对话照常跟着最新。
  @Test func whatTheMacWritesWhileThePhoneFillsInAfterAnUpdateArrivesWithoutWaiting() async throws {
    try await macWritesWhatTheOldBuildMisses()
    try await pull(phone, as: OldBuild(cloud: cloud))
    try await updatePhone()
    let app = Opening(cloud: cloud, limit: .max)
    let puller = ZonePuller(source: app, coordinator: phone.coordinator)

    #expect(try await puller.pull().caughtUp)
    #expect(await app.asked.count == 2)
    #expect(await phone.coordinator.state.catchingUp == false)

    let receipt = try await mac.store.createCard(body: "补列途中 Mac 写的")
    try await push(mac)
    try await puller.pull()
    #expect(try await phone.store.card(receipt.id) != nil)
    #expect(try await phone.coordinator.owesPage())

    try await puller.pullThrough(phone.coordinator)
    try await phoneHasEverything()
  }

  /// 新手机第一次同步走到一半就升级：接着往下走，不从头来；升级前已经落的那几页缺的列与表，走完随后补上。
  @Test func updatingHalfwayThroughTheFirstSyncContinuesAndFillsInTheEarlierPages() async throws {
    try await macWritesWhatTheOldBuildMisses()
    await cloud.inject(pageSize: 100) { _ in nil }
    let old = ZonePuller(source: OldBuild(cloud: cloud), coordinator: phone.coordinator)
    for _ in 0..<4 { #expect(try await old.pull() == .catchingUp) }
    try await updatePhone()

    let app = Opening(cloud: cloud, limit: .max)
    try await pull(phone, as: app)

    // 卡 450 条、记忆 150 条、默认项目与门槛：每页 100，走过 4 页，还剩 3 页
    #expect(await app.asked.prefix { $0 == Opening.changes }.count == 3)
    try await phoneHasEverything()
  }

  /// Mac 归档了 450 张卡（旧版不认得归档时刻）、记下 150 条记忆（旧版没有这张表）。
  private func macWritesWhatTheOldBuildMisses() async throws {
    for index in 0..<450 { try await mac.store.archive(try await mac.store.createCard(body: "第 \(index) 张").id) }
    for index in 0..<150 { _ = try await mac.store.noteCueLine("第 \(index) 条", source: .you) }
    try await push(mac)
  }

  /// 迁移只给本机加空列，令牌、已拉到的记录、走到一半的同步原样留着。
  private func updatePhone() async throws {
    let known = SyncCoordinator.syncedFields.filter { !$0.hasPrefix("\(Self.newTable.rawValue).") && $0 != "cards.\(Self.newColumn)" }
    try await phone.store.setSyncState(SyncCoordinator.pulledFieldsKey, SyncCoordinator.encode(known))
    await cloud.inject(pageSize: 100) { _ in nil }
  }

  private func phoneHasEverything() async throws {
    #expect(try await phone.store.modifiedAts(in: .cards) == mac.store.modifiedAts(in: .cards))
    #expect(try await phone.store.modifiedAts(in: Self.newTable) == mac.store.modifiedAts(in: Self.newTable))
    let archived = "SELECT id, \(Self.newColumn) FROM cards ORDER BY id"
    #expect(try RawDB(phone.fixture.url).rows(archived) == RawDB(mac.fixture.url).rows(archived))
    #expect(try await phone.reconcileDelta().saves.isEmpty)
  }

  private func push(_ rig: Rig) async throws {
    for lane in Lane.allCases {
      let batch = try await rig.coordinator.nextBatch(lane, limit: .max)
      guard !batch.isEmpty else { continue }
      _ = await rig.coordinator.sent(await cloud.upload(saving: batch.saves, deleting: batch.deletes), for: batch)
    }
  }

  private func pull(_ rig: Rig, as source: (any ZoneChangeSource)? = nil) async throws {
    try await ZonePuller(source: source ?? cloud, coordinator: rig.coordinator).pullThrough(rig.coordinator)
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

  func records(_ ids: [CKRecord.ID], keys: [String]) async throws -> [CKRecord] {
    try await cloud.records(ids, keys: keys).filter { $0.recordType != VersionMixTests.newTable.rawValue }.map(Self.old)
  }

  func records(of type: String, after cursor: Data?) async throws -> RecordPage {
    let page = try await cloud.records(of: type, after: cursor)
    return RecordPage(records: page.records.map(Self.old), next: page.next)
  }

  private static func old(_ record: CKRecord) -> CKRecord {
    let copy = record.copy() as! CKRecord
    copy[VersionMixTests.newColumn] = nil
    return copy
  }
}

/// 手机打开一次：发满 `limit` 个请求就被切走（下一个断掉）。记下每个请求要的是什么。
private actor Opening: ZoneChangeSource {
  struct Left: Error {}
  static let changes = "新变更"
  let cloud: SimulatedCloud
  let limit: Int
  private(set) var asked: [String] = []

  init(cloud: SimulatedCloud, limit: Int) {
    self.cloud = cloud
    self.limit = limit
  }

  private func ask(_ what: String) throws {
    if asked.count == limit { throw Left() }
    asked.append(what)
  }

  func changes(since token: Data?, keys: [String]) async throws -> ZoneChangeBatch {
    try ask(Self.changes)
    return try await cloud.changes(since: token, keys: keys)
  }

  func records(_ ids: [CKRecord.ID], keys: [String]) async throws -> [CKRecord] {
    try ask("按名字从 \(ids.first?.recordName ?? "") 起")
    return try await cloud.records(ids, keys: keys)
  }

  func records(of type: String, after cursor: Data?) async throws -> RecordPage {
    try ask("\(type) 从 \(cursor.map { String(decoding: $0, as: UTF8.self) } ?? "头") 起")
    return try await cloud.records(of: type, after: cursor)
  }
}
