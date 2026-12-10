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
    phone = try Rig()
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
