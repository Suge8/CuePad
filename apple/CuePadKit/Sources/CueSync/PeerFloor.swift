import CloudKit
import CueStore
import Foundation

struct PeerFloor {
  static let recordType = "syncFloor"
  static let field = "version"
  let id: CKRecord.ID

  init(zoneID: CKRecordZone.ID) { id = CKRecord.ID(recordName: Self.recordType, zoneID: zoneID) }

  static func version(in records: [CKRecord]) -> Int? {
    records.first { $0.recordType == recordType }.flatMap { ($0[field] as? NSNumber)?.intValue }
  }

  func settle(_ cloud: some ZoneChangeSource & RecordUploader, coordinator: SyncCoordinator) async throws {
    var floor: CKRecord?
    do {
      floor = try await coordinator.confirmZone { try await ask(cloud, coordinator) }
    } catch let error as CKError where [.zoneNotFound, .userDeletedZone].contains(error.code) {
      guard await coordinator.zoneMissing(deletedByUser: error.code == .userDeletedZone) else { throw SyncPaused() }
      try await cloud.saveZone()
      try await coordinator.confirmZone { nil }
    }
    floor = try await raise(floor, cloud, coordinator)
    // 门槛怎么定下的（已有、本机建的、别台抢先建的）都从这里走：上传从此能开始，生日要先记下，之后迟到的「区不在」才认得出过时
    try await coordinator.confirmZone { [floor] in floor }
  }

  private func ask(_ cloud: some ZoneChangeSource, _ coordinator: SyncCoordinator) async throws -> CKRecord? {
    try await hedged(after: RequestLimits.hedge, timing: coordinator.store.timing) { [id] in try await cloud.records([id]) }.first
  }

  /// 把门槛抬到这一版要的，交回服务器上现在的那份。被别台抢先时重新问一次，不用冲突错误里带的那份：
  /// 比生日靠创建时刻，CloudKit 在那里带不带它没核实过，不带就会被当成区换过。
  private func raise(_ server: CKRecord?, _ cloud: some ZoneChangeSource & RecordUploader, _ coordinator: SyncCoordinator) async throws -> CKRecord? {
    var server = server
    let required = CueStore.peerFloor
    while true {
      let found = server.map { [$0] } ?? []
      try await coordinator.meet(found)
      if let version = Self.version(in: found), version >= required { return server }
      let record = server ?? CKRecord(recordType: Self.recordType, recordID: id)
      record[Self.field] = required as NSNumber
      let sent = try await cloud.upload(saving: [record], deleting: [])
      guard let (_, error) = sent.failedSaves.first else { return sent.saved.first }
      guard error.code == .serverRecordChanged else { throw error }
      server = try await ask(cloud, coordinator)
    }
  }
}
