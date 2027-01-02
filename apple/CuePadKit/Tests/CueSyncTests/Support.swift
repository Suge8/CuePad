import CloudKit
@_exported import CueTestSupport
import CueStore
import Foundation

@testable import CueSync

actor FakeZone: ZoneChangeSource {
  private(set) var calls: [(token: Data?, keys: [String]?)] = []
  private(set) var fetches: [[CKRecord.ID]] = []
  private var responses: [Result<ZoneChangeBatch, any Error>]
  var server: [CKRecord.ID: CKRecord] = [:]

  init(_ responses: [Result<ZoneChangeBatch, any Error>], server: [CKRecord] = []) {
    self.responses = responses
    self.server = Dictionary(uniqueKeysWithValues: server.map { ($0.recordID, $0) })
  }

  func changes(since token: Data?, keys: [String]) async throws -> ZoneChangeBatch {
    calls.append((token, keys))
    return try responses.removeFirst().get()
  }

  func records(_ ids: [CKRecord.ID], keys: [String]) async throws -> [CKRecord] {
    fetches.append(ids)
    return ids.compactMap { server[$0] }
  }

  func records(of type: String, after cursor: Data?) async throws -> RecordPage {
    RecordPage(records: server.values.filter { $0.recordType == type }, next: nil)
  }
}

actor FakeUploader: RecordUploader {
  private(set) var batches: [(saves: [String], deletes: [String])] = []
  private var gate: CheckedContinuation<Void, Never>?
  private var holding: Bool

  init(holding: Bool = false) { self.holding = holding }

  func upload(saving: [CKRecord], deleting: [CKRecord.ID]) async throws -> SentRecords {
    batches.append((saving.map(\.recordID.recordName), deleting.map(\.recordName)))
    if holding {
      holding = false
      await withCheckedContinuation { gate = $0 }
    }
    return SentRecords(saved: saving, deleted: deleting)
  }

  func saveZone() async throws {}

  func release() {
    gate?.resume()
    gate = nil
  }

  func waitUntil(_ what: String, _ check: @escaping @Sendable ([(saves: [String], deletes: [String])]) -> Bool) async throws {
    try await eventually(what) { check(batches) }
  }

  func uploaded(_ name: String) async throws { try await waitUntil("上传出现 \(name)") { $0.contains { $0.saves.contains(name) } } }
  func deleted(_ name: String) async throws { try await waitUntil("删除出现 \(name)") { $0.contains { $0.deletes.contains(name) } } }
}

let testZone = CKRecordZone.ID(zoneName: "CuePadTest", ownerName: CKCurrentUserDefaultName)

extension ZonePuller {
  /// 一次拉取只往前走一页（全区扫描或补列）：接着拉到不欠，同 `CloudSync` 听着 `pageOwed` 接着叫。
  func pullThrough(_ coordinator: SyncCoordinator) async throws {
    repeat { try await pull() } while try await coordinator.owesPage()
  }
}

struct Rig {
  let fixture: Fixture
  let coordinator: SyncCoordinator
  var store: CueStore { fixture.store }

  init(timing: Timing = .system, directory: URL = TestLibraries.makeDirectory(), host: String? = "mac") throws {
    fixture = try Fixture(timing: timing, directory: directory, host: host)
    coordinator = SyncCoordinator(store: fixture.store, zoneID: testZone)
  }

  func recordID(_ id: UUID) -> CKRecord.ID { CKRecord.ID(recordName: id.uuidString.lowercased(), zoneID: testZone) }

  @discardableResult
  func simulatePush() async throws -> [CKRecord] {
    var saved: [CKRecord] = []
    for lane in Lane.allCases {
      let batch = try await coordinator.nextBatch(lane, limit: .max)
      guard !batch.isEmpty else { continue }
      let stamped = batch.saves.map { $0.stamped() }
      _ = await coordinator.sent(SentRecords(saved: stamped, deleted: batch.deletes))
      saved += stamped
    }
    return saved
  }

  func reconcileDelta() async throws -> (saves: Set<String>, deletes: Set<String>) {
    let pending = try await store.pendingSync()
    return (Set(pending.saves.map(\.id)), Set(pending.deletes))
  }

  func id(_ uuid: UUID) -> String { uuid.uuidString.lowercased() }
}

func remoteRecord(_ table: Table, id: UUID = UUID(), _ fields: [String: SQLValue]) -> CKRecord {
  var all = fields
  all["id"] = .text(id.uuidString.lowercased())
  return RecordMapper.record(from: SyncRow(table: table, fields: all), zoneID: testZone)
}

func projectFields(name: String, modifiedAt: Int64) -> [String: SQLValue] {
  [
    "name": .text(name), "icon": .null, "color": .text("#111"), "isPinned": .int(0),
    "deletedAt": .null, "createdAt": .int(1_000), "modifiedAt": .int(modifiedAt),
  ]
}

func cardFields(
  project: UUID = Project.defaultID, body: String, modifiedAt: Int64, sortKey: String = "V"
) -> [String: SQLValue] {
  [
    "projectID": .text(project.uuidString.lowercased()), "body": .text(body),
    "isPinned": .int(0), "variableValues": .text("{}"),
    "sortKey": .text(sortKey), "deletedAt": .null, "createdAt": .int(1_000), "modifiedAt": .int(modifiedAt),
    "conflictOf": .null,
  ]
}

func sendFields(kind: String, modifiedAt: Int64) -> [String: SQLValue] {
  [
    "content": .text("snapshot"), "targetKind": .text(kind), "targetName": .text("somewhere"),
    "targetRef": .null, "cardID": .null, "sentAt": .int(2_000), "modifiedAt": .int(modifiedAt),
  ]
}

struct Loopback {
  let a: Rig
  let b: Rig
  let cloud = SimulatedCloud()

  func exchange() async throws {
    try await deliver(from: a, to: b)
    try await deliver(from: b, to: a)
  }

  func deliver(from: Rig, to: Rig, lanes: [Lane] = Lane.allCases) async throws {
    for lane in lanes { try await deliver(from: from, to: to, lane: lane) }
    try await deliverFiles(from: from, to: to)
  }

  /// 只送记录，文件还没到。
  func deliver(from: Rig, to: Rig, lane: Lane) async throws {
    let batch = try await from.coordinator.nextBatch(lane, limit: .max)
    guard !batch.isEmpty else { return }
    let deletions: [(id: CKRecord.ID, recordType: String)] = try batch.deletes.compactMap { id in
      let type = try RawDB(from.fixture.url).rows("SELECT recordType FROM syncRecords WHERE recordName = '\(id.recordName)'").first?[0]
      return type.map { (id, $0) }
    }
    _ = await from.coordinator.sent(SentRecords(saved: batch.saves, deleted: batch.deletes))
    try await to.coordinator.pulled(batch.saves, deletions)
  }

  private func deliverFiles(from: Rig, to: Rig) async throws {
    for name in try await from.store.pendingAttachments() {
      guard let record = try await from.coordinator.takeFile(name), let key = RecordMapper.row(from: record)?.attachmentKey else { continue }
      _ = await from.coordinator.sent(await cloud.uploadFile(record) { _ in })
      await from.coordinator.fileDone(name)
      try await to.coordinator.pulled([record.withoutFile], [])
      let fetcher = FileFetcher(coordinator: to.coordinator, board: TransferBoard())
      await fetcher.start(cloud)
      _ = try await fetcher.fetch(key)
      await fetcher.stop(final: true)
    }
  }
}

extension CueStore {
  func modifiedAts(in table: Table) throws -> [String: Int64] {
    let rows = try RawDB(URL(filePath: databasePath)).rows("SELECT id, modifiedAt FROM \(table.rawValue)")
    return Dictionary(uniqueKeysWithValues: rows.map { ($0[0], Int64($0[1])!) })
  }
}

extension SyncCoordinator {
  func record(for id: CKRecord.ID) async throws -> CKRecord? { try await record(for: id, unpulled: unpulledColumns()) }

  func owesPage() async throws -> Bool {
    if try await scanInProgress() != nil { return true }
    return try await fillInProgress() != nil
  }

  func sent(_ sent: SentRecords) async -> SendOutcome {
    await self.sent(sent, for: OutgoingBatch(saves: sent.saved + sent.failedSaves.map(\.record), deletes: sent.deleted + sent.failedDeletes.map(\.id), zoneEpoch: zoneEpoch))
  }
}
