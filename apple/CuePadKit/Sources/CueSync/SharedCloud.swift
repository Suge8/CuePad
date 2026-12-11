import CloudKit
import CueStore
import Foundation
import SQLite3

#if DEBUG
/// 同步测量的模拟云（`sync-bench.py` 默认）：同一台机器上几个进程共用一个 SQLite 文件当同步区，不连 iCloud、不吃设备限流。
/// 每个请求按延迟模型睡一段（`Latency`，脚本写在目录里的 latency.json，数值与出处只在脚本头注释；没有这个文件就不睡）。
/// 不模拟：改记录冲突（serverRecordChanged）、cloudd 的排队。限流、空间满与单条失败只在脚本要时注入（`admit`、`quotaFile`、`failFile`）。
/// 删区同 `SimulatedCloud.deleteZone`（删除全部数据，`eraseAll`）：删后同步区的请求回 zoneNotFound，再建后旧令牌回 changeTokenExpired（令牌带着区的代数），
/// 门槛记录带区建起的时刻（`creationDate`），各台对得出区换过（`SyncCoordinator.confirmZone`）。
struct SharedCloud: SyncCloud {
  struct Latency: Decodable, Sendable {
    var upload: [Double]
    var fetch: [Double]
    var records: [Double]
    var other: [Double]
    var assetUp: Double?
    var assetDown: Double?

    static let none = Latency(upload: [0, 0], fetch: [0, 0], records: [0, 0], other: [0, 0])

    static func transfer(_ records: [CKRecord], rate: Double?) -> Double {
      guard let rate, rate > 0 else { return 0 }
      return Double(records.compactMap(\.fileBytes).reduce(0, +)) / rate
    }

    static func draw(_ spec: [Double]) -> Double {
      guard spec.count == 2, spec[0] > 0 else { return 0 }
      let sigma = log(max(spec[1], spec[0]) / spec[0]) / 1.645
      let normal = sqrt(-2 * log(Double.random(in: Double.ulpOfOne..<1))) * cos(2 * .pi * Double.random(in: 0..<1))
      return spec[0] * exp(sigma * normal)
    }
  }

  let path: String
  let latency: Latency
  private let throttleFile: URL
  /// 脚本放了这个文件就是 iCloud 空间满了：带文件的保存逐条以 quotaExceeded 被拒（别的记录照收）。
  private let quotaFile: URL
  /// 脚本放了这个文件（内容是 0 到 1 的比例）：上传里每条按这个比例失败，区忙或连接断开各半，没写进云。
  private let failFile: URL

  private struct Throttle: Decodable {
    var until: Double
    var retryAfter: Double
  }
  private static let page = 200
  private static let zoneID = CloudSync.zoneID

  init(directory: URL) {
    path = directory.appending(path: "cloud.sqlite").path()
    throttleFile = directory.appending(path: "throttle.json")
    quotaFile = directory.appending(path: "quota-full")
    failFile = directory.appending(path: "fail-items")
    latency = (try? JSONDecoder().decode(Latency.self, from: Data(contentsOf: directory.appending(path: "latency.json")))) ?? .none
  }

  func accountStatus() async throws -> CKAccountStatus { await wait(latency.other); return .available }
  func accountName() async throws -> String { await wait(latency.other); return "sync-bench" }

  func relaySecret() async throws -> Data {
    try admit("other")
    await wait(latency.other)
    return try database { db in
      if let secret = try db.blob("SELECT value FROM meta WHERE key = 'relaySecret'") { return secret }
      let secret = Data((0..<RelaySecret.length).map { _ in UInt8.random(in: 0...255) })
      try db.run("INSERT OR IGNORE INTO meta (key, value) VALUES ('relaySecret', ?)", secret)
      return try db.blob("SELECT value FROM meta WHERE key = 'relaySecret'") ?? secret
    }
  }

  func changes(since token: Data?, keys: [String]) async throws -> ZoneChangeBatch {
    let total = Latency.draw(latency.fetch)
    let row = try admit("fetch", drawn: total)
    try? await Task.sleep(for: .seconds(total * 0.6))
    let batch = try database { db in
      let epoch = try Self.zone(db)
      guard Self.epoch(of: token) == epoch else { throw CKError(.changeTokenExpired) }
      var batch = try Self.changes(in: "records", zoneID: Self.zoneID, since: token.map(Self.seq), db)
      batch.token = Data("\(epoch):".utf8) + batch.token
      return batch
    }
    let landed = Date.now.timeIntervalSince1970
    try? await Task.sleep(for: .seconds(total * 0.4))
    finish(row, landed: landed, names: batch.modifications.map { "\($0.recordType):\($0.recordID.recordName)" } + batch.deletions.map { "\($0.recordType):\($0.id.recordName)" })
    return batch
  }

  func records(_ ids: [CKRecord.ID]) async throws -> [CKRecord] {
    let row = try admit("records")
    await wait(latency.records)
    let found = try database { db in
      _ = try Self.zone(db)
      return try ids.compactMap { id in try db.blob("SELECT data FROM records WHERE name = ?", id.recordName).map { try Self.record($0) } }
    }
    finish(row, landed: Date.now.timeIntervalSince1970, names: found.map { "\($0.recordType):\($0.recordID.recordName)" })
    return found
  }

  func uploadFile(_ record: CKRecord, progress: @escaping @Sendable (Double) -> Void) async throws -> SentRecords {
    try await upload(saving: [record], deleting: [], progress: progress)
  }

  func resumedFileUploads() async throws -> [ResumedUpload] { [] }

  func downloadFile(_ id: CKRecord.ID, progress: @escaping @Sendable (Double) -> Void) async throws -> CKRecord? {
    let row = try admit("file-download")
    await wait(latency.records)
    let found = try database { db in try db.blob("SELECT data FROM records WHERE name = ?", id.recordName).map { try Self.record($0, withFile: true) } }
    await transfer(Latency.transfer(found.map { [$0] } ?? [], rate: latency.assetDown), progress)
    finish(row, landed: Date.now.timeIntervalSince1970, names: found.map { ["\($0.recordType):\($0.recordID.recordName)"] } ?? [])
    return found
  }

  private func transfer(_ seconds: Double, _ progress: @Sendable (Double) -> Void) async {
    let began = ContinuousClock.now
    progress(0)
    while seconds > 0 {
      let done = (ContinuousClock.now - began).seconds / seconds
      guard done < 1 else { break }
      progress(done)
      try? await Task.sleep(for: .seconds(min(Self.progressTick, seconds * (1 - done))))
    }
    progress(1)
  }

  private static let progressTick = 0.26

  func upload(saving: [CKRecord], deleting: [CKRecord.ID]) async throws -> SentRecords {
    try await upload(saving: saving, deleting: deleting) { _ in }
  }

  private func upload(saving: [CKRecord], deleting: [CKRecord.ID], progress: @Sendable (Double) -> Void) async throws -> SentRecords {
    let total = Latency.draw(latency.upload)
    let files = saving.contains { $0.fileBytes != nil }
    let row = try admit(files ? "file-upload" : "upload", drawn: total)
    try? await Task.sleep(for: .seconds(total * 0.6))
    if files, FileManager.default.fileExists(atPath: quotaFile.path) {
      finish(row, landed: Date.now.timeIntervalSince1970, names: [])
      return SentRecords(failedSaves: saving.map { ($0, CKError(.quotaExceeded)) })
    }
    let rate = (try? String(contentsOf: failFile, encoding: .utf8)).flatMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
    let injected = Dictionary(uniqueKeysWithValues: (saving.map(\.recordID) + deleting).filter { _ in Double.random(in: 0..<1) < rate }.map { id in
      (id, Bool.random() ? CKError(.zoneBusy, userInfo: [CKErrorRetryAfterKey: 1]) : CKError(.networkFailure, userInfo: [NSUnderlyingErrorKey: URLError(.networkConnectionLost)]))
    })
    var gone = false
    do { _ = try database(Self.zone) } catch CKError.zoneNotFound { gone = true }
    let failing = gone ? Dictionary(uniqueKeysWithValues: (saving.map(\.recordID) + deleting).map { ($0, CKError(.zoneNotFound)) }) : injected
    var (saved, deleted) = (saving.filter { failing[$0.recordID] == nil }, deleting.filter { failing[$0] == nil })
    await transfer(Latency.transfer(saved, rate: latency.assetUp), progress)
    saved = try database { db in
      let born = try db.double("SELECT value FROM meta WHERE key = 'born'") ?? Date.now.timeIntervalSince1970
      try db.run("INSERT OR IGNORE INTO meta (key, value) VALUES ('born', ?)", born)
      let stamped = saved.map { $0.recordType == PeerFloor.recordType ? $0.stamped(created: Date(timeIntervalSince1970: born)) : $0 }
      try Self.write(into: "records", saving: stamped, deleting: deleted, db)
      return stamped
    }
    let landed = Date.now.timeIntervalSince1970
    try? await Task.sleep(for: .seconds(total * 0.4))
    finish(row, landed: landed, names: saved.map { "\($0.recordType):\($0.recordID.recordName)" } + deleted.map { "-:\($0.recordName)" } + failing.keys.map { "!:\($0.recordName)" })
    return SentRecords(
      saved: saved, failedSaves: saving.compactMap { record in failing[record.recordID].map { (record, $0) } },
      deleted: deleted, failedDeletes: deleting.compactMap { id in failing[id].map { (id, $0) } })
  }

  func saveZone() async throws {
    try admit("other")
    await wait(latency.other)
    try database { db in
      guard try db.double("SELECT value FROM meta WHERE key = 'gone'") != nil else { return }
      try db.run("DELETE FROM meta WHERE key = 'gone'")
      try db.run("INSERT OR REPLACE INTO meta (key, value) VALUES ('epoch', ?)", (try db.double("SELECT value FROM meta WHERE key = 'epoch'") ?? 0) + 1)
      try db.run("INSERT OR REPLACE INTO meta (key, value) VALUES ('born', ?)", Date.now.timeIntervalSince1970)
    }
  }

  func eraseAll() async throws {
    try admit("other")
    await wait(latency.other)
    try database { db in
      try db.run("BEGIN IMMEDIATE")
      do {
        try db.run("DELETE FROM records")
        try db.run("DELETE FROM diagnostics")
        try db.run("DELETE FROM meta WHERE key IN ('relaySecret', 'born')")
        try db.run("INSERT OR REPLACE INTO meta (key, value) VALUES ('gone', 1.0)")
        try db.run("COMMIT")
      } catch {
        try? db.run("ROLLBACK")
        throw error
      }
    }
  }

  /// 同步区这一代的序号；区删了（还没再建）抛 zoneNotFound。
  private static func zone(_ db: Connection) throws -> Int {
    guard try db.double("SELECT value FROM meta WHERE key = 'gone'") == nil else { throw CKError(.zoneNotFound) }
    return Int(try db.double("SELECT value FROM meta WHERE key = 'epoch'") ?? 0)
  }

  /// 令牌是"代数:序号"。
  private static func epoch(of token: Data?) -> Int {
    guard let token, let text = String(data: token, encoding: .utf8), let colon = text.firstIndex(of: ":") else { return 0 }
    return Int(text[..<colon]) ?? 0
  }

  private static func seq(_ token: Data) -> Data {
    guard let text = String(data: token, encoding: .utf8), let colon = text.firstIndex(of: ":") else { return token }
    return Data(text[text.index(after: colon)...].utf8)
  }

  func diagnosticChanges(since token: Data?) async throws -> ZoneChangeBatch {
    let row = try admit("diagnostics-fetch")
    await wait(latency.fetch)
    let batch = try database { db in
      guard try db.double("SELECT COUNT(*) FROM diagnostics") ?? 0 > 0 else { throw CKError(.zoneNotFound) }
      return try Self.changes(in: "diagnostics", zoneID: DiagnosticZone.zoneID, since: token, db)
    }
    finish(row, landed: Date.now.timeIntervalSince1970, names: batch.modifications.map(\.recordID.recordName))
    return batch
  }

  func uploadDiagnostics(saving: [CKRecord], deleting: [CKRecord.ID]) async throws -> SentRecords {
    let row = try admit("diagnostics-upload")
    await wait(latency.upload)
    try database { db in try Self.write(into: "diagnostics", saving: saving, deleting: deleting, db) }
    finish(row, landed: Date.now.timeIntervalSince1970, names: saving.map(\.recordID.recordName) + deleting.map { "-:\($0.recordName)" })
    return SentRecords(saved: saving, deleted: deleting)
  }

  private static func changes(in table: String, zoneID: CKRecordZone.ID, since token: Data?, _ db: Connection) throws -> ZoneChangeBatch {
    let after = token.flatMap { Int64(String(decoding: $0, as: UTF8.self)) } ?? 0
    let rows = try db.rows("SELECT seq, name, type, data FROM \(table) WHERE seq > ? ORDER BY seq LIMIT \(page + 1)", after)
    let taken = rows.prefix(page)
    var batch = ZoneChangeBatch(modifications: [], deletions: [], token: Data(String(taken.last?.seq ?? after).utf8), moreComing: rows.count > page)
    for row in taken {
      if let data = row.data {
        batch.modifications.append(try record(data))
      } else {
        batch.deletions.append((CKRecord.ID(recordName: row.name, zoneID: zoneID), row.type))
      }
    }
    return batch
  }

  private static func write(into table: String, saving: [CKRecord], deleting: [CKRecord.ID], _ db: Connection) throws {
    try db.run("BEGIN IMMEDIATE")
    do {
      for record in saving {
        let data = try NSKeyedArchiver.archivedData(withRootObject: record, requiringSecureCoding: true)
        try db.run("INSERT OR REPLACE INTO \(table) (name, type, data, seq) VALUES (?, ?, ?, (SELECT IFNULL(MAX(seq), 0) + 1 FROM \(table)))",
                   record.recordID.recordName, record.recordType, data)
      }
      for id in deleting {
        try db.run("UPDATE \(table) SET data = NULL, seq = (SELECT IFNULL(MAX(seq), 0) + 1 FROM \(table)) WHERE name = ?", id.recordName)
      }
      try db.run("COMMIT")
    } catch {
      try? db.run("ROLLBACK")
      throw error
    }
  }
  func subscriptions() async throws -> [CKSubscription.ID: CKSubscription] { [:] }
  func save(_ subscription: CKSubscription) async throws {}
  func delete(_ id: CKSubscription.ID) async throws {}

  /// 记下这个请求，限流窗口里按 CloudKit 的设备限流回：到了服务器的回 429、带 `retryAfter`，并记下这台在那之前不再收（几个进程共用一份，同设备限流）；
  /// 那之前来的当场回"被上一次 429 限着"（结果记 early），Retry-After 是剩下的秒数。窗口过了照常。
  @discardableResult
  private func admit(_ kind: String, drawn: Double? = nil) throws -> Int64 {
    let now = Date.now.timeIntervalSince1970
    let window = try? JSONDecoder().decode(Throttle.self, from: Data(contentsOf: throttleFile))
    let (row, refused): (Int64, Double?) = try database { db in
      try db.run("BEGIN IMMEDIATE")
      do {
        let blocked = try db.double("SELECT value FROM meta WHERE key = 'blockedUntil'") ?? 0
        var result = "ok", wait: Double?
        if now < blocked {
          (result, wait) = ("early", blocked - now)
        } else if let window, now < window.until {
          (result, wait) = ("429", window.retryAfter)
          try db.run("INSERT OR REPLACE INTO meta (key, value) VALUES ('blockedUntil', ?)", now + window.retryAfter)
        }
        try db.run("INSERT INTO requests (t, pid, kind, result, wait, drawn) VALUES (?, ?, ?, ?, ?, ?)", now, Int64(getpid()), kind, result, wait as Any, drawn as Any)
        let row = db.lastRow
        try db.run("COMMIT")
        return (row, wait)
      } catch {
        try? db.run("ROLLBACK")
        throw error
      }
    }
    if let refused { throw CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: refused]) }
    return row
  }

  private func finish(_ row: Int64, landed: Double, names: [String]) {
    try? database {
      try $0.run("UPDATE requests SET done = ?, landed = ?, names = ? WHERE rowid = ?", Date.now.timeIntervalSince1970, landed, names.joined(separator: ","), row)
    }
  }

  private func wait(_ spec: [Double]) async { try? await Task.sleep(for: .seconds(Latency.draw(spec))) }

  private static func record(_ data: Data, withFile: Bool = false) throws -> CKRecord {
    guard let record = try NSKeyedUnarchiver.unarchivedObject(ofClass: CKRecord.self, from: data) else { throw CKError(.internalError) }
    if !withFile { record[RecordMapper.fileKey] = nil }
    return record
  }

  private func database<T>(_ body: (Connection) throws -> T) throws -> T {
    let db = try Connection(path)
    defer { db.close() }
    return try body(db)
  }

  private final class Connection {
    private var handle: OpaquePointer?

    init(_ path: String) throws {
      guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else { throw failure }
      sqlite3_busy_timeout(handle, 10_000)
      try exec("""
        PRAGMA journal_mode = WAL;
        CREATE TABLE IF NOT EXISTS records (name TEXT PRIMARY KEY, type TEXT NOT NULL, data BLOB, seq INTEGER NOT NULL);
        CREATE INDEX IF NOT EXISTS records_seq ON records(seq);
        CREATE TABLE IF NOT EXISTS diagnostics (name TEXT PRIMARY KEY, type TEXT NOT NULL, data BLOB, seq INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value BLOB);
        CREATE TABLE IF NOT EXISTS requests (t REAL NOT NULL, pid INTEGER NOT NULL, kind TEXT NOT NULL, result TEXT NOT NULL, wait REAL, drawn REAL, done REAL, landed REAL, names TEXT);
        """)
    }

    func close() { sqlite3_close(handle) }

    var lastRow: Int64 { sqlite3_last_insert_rowid(handle) }

    private var failure: CKError {
      CKError(.internalError, userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(handle))])
    }

    private func exec(_ sql: String) throws {
      guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure }
    }

    func run(_ sql: String, _ values: Any...) throws {
      try query(sql, values) { _ in }
    }

    func blob(_ sql: String, _ values: Any...) throws -> Data? {
      var found: Data?
      try query(sql, values) { statement in found = Self.data(statement, 0) }
      return found
    }

    func double(_ sql: String, _ values: Any...) throws -> Double? {
      var found: Double?
      try query(sql, values) { statement in found = sqlite3_column_double(statement, 0) }
      return found
    }

    func rows(_ sql: String, _ values: Any...) throws -> [(seq: Int64, name: String, type: String, data: Data?)] {
      var rows: [(seq: Int64, name: String, type: String, data: Data?)] = []
      try query(sql, values) { statement in
        rows.append((sqlite3_column_int64(statement, 0), String(cString: sqlite3_column_text(statement, 1)),
                     String(cString: sqlite3_column_text(statement, 2)), Self.data(statement, 3)))
      }
      return rows
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func query(_ sql: String, _ values: [Any], _ row: (OpaquePointer) -> Void) throws {
      var statement: OpaquePointer?
      guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure }
      defer { sqlite3_finalize(statement) }
      for (index, value) in values.enumerated() {
        let at = Int32(index + 1)
        switch value {
        case let text as String: sqlite3_bind_text(statement, at, text, -1, Self.transient)
        case let number as Int64: sqlite3_bind_int64(statement, at, number)
        case let number as Double: sqlite3_bind_double(statement, at, number)
        case let data as Data: _ = data.withUnsafeBytes { sqlite3_bind_blob(statement, at, $0.baseAddress, Int32(data.count), Self.transient) }
        default: sqlite3_bind_null(statement, at)
        }
      }
      while true {
        switch sqlite3_step(statement) {
        case SQLITE_ROW: row(statement)
        case SQLITE_DONE: return
        default: throw failure
        }
      }
    }

    private static func data(_ statement: OpaquePointer, _ column: Int32) -> Data? {
      guard sqlite3_column_type(statement, column) != SQLITE_NULL else { return nil }
      let count = Int(sqlite3_column_bytes(statement, column))
      guard count > 0, let bytes = sqlite3_column_blob(statement, column) else { return Data() }
      return Data(bytes: bytes, count: count)
    }
  }
}

extension CKRecord {
  var fileBytes: Int? {
    guard let url = (self[RecordMapper.fileKey] as? CKAsset)?.fileURL else { return nil }
    return (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
  }
}
#endif
