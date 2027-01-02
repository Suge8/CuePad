import CloudKit
import CueStore
import Foundation
import os

extension SyncCoordinator {
  func applyFetched(_ modifications: [CKRecord], _ deletions: [(id: CKRecord.ID, recordType: String)]) async throws {
    var changes: [RemoteChange] = []
    for record in modifications where record.recordType != PeerFloor.recordType && !RecordMapper.retired.contains(record.recordType) {
      guard let row = RecordMapper.row(from: record) else {
        report(.unknownType, kind: .incoming, recordType: record.recordType, recordName: record.recordID.recordName)
        continue
      }
      if row.table == .deliveryRequests { traceArrival(of: record, row) }
      changes.append(.save(row, systemFields: RecordMapper.encodeSystemFields(record), serverAt: record.creationDate))
    }
    for (id, recordType) in deletions where !RecordMapper.retired.contains(recordType) {
      guard let table = RecordMapper.table(named: recordType) else {
        report(.unknownType, kind: .incoming, recordType: recordType, recordName: id.recordName)
        continue
      }
      changes.append(.delete(SyncKey(table: table, id: id.recordName)))
    }
    try await land(changes)
  }

  func land(_ changes: [RemoteChange]) async throws {
    for row in changes.compactMap(\.row) { downloaded(row.table.rawValue, bytes: row.bytes) }
    let failures = try await store.applyRemote(changes, filling: try await unpulledColumns())
    let failed = Dictionary(failures.map { ($0.recordName, $0.message) }, uniquingKeysWith: { $1 })
    var unapplied = try await unappliedRecords()
    let before = unapplied
    for key in changes.map(\.key) {
      if failed[key.id] == nil {
        unapplied[key.id] = nil
        facts.issues.removeAll { $0.kind == .incoming && $0.problem == .local && $0.recordName == key.id }
      } else {
        unapplied[key.id] = key.table
      }
    }
    if unapplied != before { try await store.setSyncState(Self.unappliedKey, unapplied.isEmpty ? nil : try JSONEncoder().encode(unapplied)) }
    for failure in failures {
      report(.local, detail: failure.message, kind: .incoming, recordType: unapplied[failure.recordName]?.rawValue, recordName: failure.recordName)
    }
  }

  private func traceArrival(of record: CKRecord, _ row: SyncRow) {
    guard case .int(let created)? = row.fields["createdAt"], case .text(let status)? = row.fields["status"],
      let stored = record.modificationDate
    else { return }
    let toServer = stored.timeIntervalSince(Date(timeIntervalSince1970: Double(created) / 1000))
    Self.log.notice(
      "投送请求到达 \(record.recordID.recordName.prefix(8), privacy: .public) \(status, privacy: .public)：创建后 \(toServer, format: .fixed(precision: 1)) 秒到服务器，再 \(Date.now.timeIntervalSince(stored), format: .fixed(precision: 1)) 秒到本机")
  }
}
