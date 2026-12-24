import CryptoKit
import CueText
import Foundation

package struct SyncKey: Hashable, Sendable {
  package var table: Table
  package var id: String
  package init(table: Table, id: String) {
    self.table = table
    self.id = id
  }
}

package struct SyncRow: Codable, Equatable, Sendable {
  package var table: Table
  package var fields: [String: SQLValue]

  package init(table: Table, fields: [String: SQLValue]) {
    self.table = table
    self.fields = fields
  }

  package var id: String {
    if case .text(let value)? = fields["id"] { value } else { "" }
  }

  package var modifiedAt: Int64 {
    if case .int(let value)? = fields["modifiedAt"] { value } else { 0 }
  }

  func text(_ column: String) -> String? {
    if case .text(let value)? = fields[column] { value } else { nil }
  }

  /// 这一版内容的指纹，认"拉到的是不是本机发出的那一版"：时间戳会撞，两台从同一版各改一次、钟都比那一版的作者慢时，都记成那一版 + 1。
  /// 发出时与拉到时都取自同一种记录映射（`RecordMapper.row`），字段一样指纹就一样。
  func digest() throws -> Int64 {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let hash = SHA256.hash(data: try encoder.encode(fields))
    return hash.withUnsafeBytes { $0.loadUnaligned(as: Int64.self) }
  }

  /// 卡自己的内容（正文、置顶），别的列不算；不是卡的为 nil。`syncRecords.syncedBody`、`syncedPinned` 记服务器上那一版的，与本机现在的比。
  var cardContent: CardContent? {
    guard table == .cards else { return nil }
    return CardContent(body: text("body") ?? "", pinned: fields["isPinned"] == .int(1))
  }
}

struct CardContent: Equatable {
  var body: String
  var pinned: Bool
}

package enum RemoteChange: Sendable {
  case save(SyncRow, systemFields: Data, serverAt: Date? = nil)
  case delete(SyncKey)

  package var key: SyncKey {
    switch self {
    case .save(let row, _, _): SyncKey(table: row.table, id: row.id)
    case .delete(let key): key
    }
  }
}

package struct SyncChange: Sendable {
  package var tables: Set<Table>
  package var urgent: Bool
}

package struct PendingSync: Equatable, Sendable {
  package var saves: [SyncKey]
  package var deletes: [String]
}

package struct RemoteFailure: Sendable {
  package var recordName: String
  package var message: String
}

extension CueStore {
  package func columnTypes(of table: Table) throws -> [String: String] {
    Dictionary(
      uniqueKeysWithValues: try db.query("SELECT name, type FROM pragma_table_info('\(table.rawValue)')") { ($0.text(0), $0.text(1)) })
  }

  package func syncRow(recordName: String) throws -> SyncRow? {
    for table in Table.synced {
      if let row = try readSyncRow(table, recordName) { return row }
    }
    return nil
  }

  func urgent(among delta: PendingSync) throws -> Bool {
    let saves = Dictionary(grouping: delta.saves, by: \.table).mapValues { $0.map(\.id) }
    for (table, urgency) in Table.live {
      guard let ids = saves[table] else { continue }
      switch urgency {
      case .always: return true
      case .when(let condition):
        if try !pendingSaves(table, where: "(\(condition)) AND t.id IN (SELECT value FROM json_each(?))", [JSONColumn.encode(ids)]).isEmpty { return true }
      case .gathered: continue
      }
    }
    guard !delta.deletes.isEmpty else { return false }
    return try db.first(
      "SELECT 1 FROM syncRecords WHERE recordName IN (SELECT value FROM json_each(?)) AND recordType IN (SELECT value FROM json_each(?))",
      [JSONColumn.encode(delta.deletes), JSONColumn.encode(Table.live.keys.map(\.rawValue))]) { _ in true } != nil
  }

  package func pendingAttachments() throws -> [String] {
    try pendingSaves(.attachments, where: "1").map(\.id)
  }

  package func attachments() throws -> [Attachment] { try select(Attachment.self) }

  /// 这个附件的记录到没到这台：正文先同步过来，记录要等那台把文件传完才有。
  public func knowsAttachment(_ key: String) throws -> Bool {
    guard let hash = AttachmentKey.parts(key)?.hash else { return false }
    return try select(Attachment.self, where: "hash = ?", [hash]).contains { $0.key == key }
  }

  package func pendingSync() throws -> PendingSync {
    var pending = PendingSync(saves: [], deletes: [])
    for table in Table.synced {
      pending.saves += try pendingSaves(table, where: "1", scanning: true)
      pending.deletes += try pendingDeletes(table)
    }
    return pending
  }

  package func pendingSync(
    since generation: Int?, in tables: [Table], urgentOnly: Bool = false, newestFirst: Bool
  ) throws -> (pending: PendingSync, generation: Int) {
    var saves: [(key: SyncKey, modifiedAt: Int64)] = [], deletes: [String] = []
    let touched = generation.flatMap(touched(after:))
    let names = touched.map { Set($0.deletes).sorted() }
    for table in tables {
      let condition: String
      switch (urgentOnly, Table.live[table]) {
      case (false, _), (true, .always), (true, .gathered): condition = "1"
      case (true, .when(let urgent)): condition = urgent
      case (true, nil): continue
      }
      if let touched {
        let ids = Set(touched.saves.filter { $0.table == table }.map(\.id)).sorted()
        if !ids.isEmpty {
          saves += try pendingVersions(table, where: "(\(condition)) AND t.id IN (SELECT value FROM json_each(?))", [JSONColumn.encode(ids)])
        }
        if let names, !names.isEmpty { deletes += try pendingDeletes(table, among: names) }
      } else {
        saves += try pendingVersions(table, where: condition, scanning: true)
        deletes += try pendingDeletes(table)
      }
    }
    if newestFirst { saves.sort { $0.modifiedAt > $1.modifiedAt } }
    return (PendingSync(saves: saves.map(\.key), deletes: deletes), syncGeneration)
  }

  package func pendingSync(among names: Set<String>, in tables: [Table] = Table.synced) throws -> PendingSync {
    let sorted = names.sorted(), ids = JSONColumn.encode(sorted)
    var pending = PendingSync(saves: [], deletes: [])
    for table in tables {
      pending.saves += try pendingSaves(table, where: "t.id IN (SELECT value FROM json_each(?))", [ids])
      pending.deletes += try pendingDeletes(table, among: sorted)
    }
    return pending
  }

  private func touched(after generation: Int) -> PendingSync? {
    guard generation < syncGeneration else { return PendingSync(saves: [], deletes: []) }
    let later = syncDeltas.drop { $0.generation <= generation }
    guard later.first?.generation == generation + 1 else { return nil }
    var union = PendingSync(saves: [], deletes: [])
    for (_, delta) in later {
      guard let delta else { return nil }
      union.saves += delta.saves
      union.deletes += delta.deletes
    }
    return union
  }

  func pendingSync(in changes: Changes) throws -> PendingSync {
    var pending = PendingSync(saves: [], deletes: [])
    for table in Table.synced {
      if let rows = changes.rows[table.rawValue] {
        pending.saves += try pendingSaves(table, where: "t.rowid IN (SELECT value FROM json_each(?))", [JSONColumn.encode(rows.sorted())])
      }
      if changes.deletedFrom.contains(table.rawValue) { pending.deletes += try pendingDeletes(table) }
    }
    if let rows = changes.rows[Table.syncRecords.rawValue] {
      let touched = try db.query(
        "SELECT recordName, recordType FROM syncRecords WHERE rowid IN (SELECT value FROM json_each(?)) AND pushedModifiedAt IS NOT NULL",
        [JSONColumn.encode(rows.sorted())]
      ) { ($0.text(0), $0.text(1)) }
      for (type, names) in Dictionary(grouping: touched, by: \.1) {
        guard let table = Table(rawValue: type) else { continue }
        pending.deletes += try pendingDeletes(table, among: names.map(\.0).sorted())
      }
    }
    return pending
  }

  private func pendingSaves(
    _ table: Table, where condition: String, _ arguments: [any SQLBindable] = [], scanning: Bool = false
  ) throws -> [SyncKey] {
    try pendingVersions(table, where: condition, arguments, scanning: scanning).map(\.key)
  }

  private func pendingVersions(
    _ table: Table, where condition: String, _ arguments: [any SQLBindable] = [], scanning: Bool = false
  ) throws -> [(key: SyncKey, modifiedAt: Int64)] {
    try db.query(
      """
      SELECT t.id, t.modifiedAt FROM \(table.rawValue) t \(scanning ? "INDEXED BY \(table.rawValue)_modified" : "")
      LEFT JOIN syncRecords s INDEXED BY syncRecords_pushed ON s.recordName = t.id
      WHERE (\(condition)) AND (s.pushedModifiedAt IS NULL OR t.modifiedAt > s.pushedModifiedAt) ORDER BY t.rowid
      """, arguments
    ) { (SyncKey(table: table, id: $0.text(0)), $0.int(1)) }
  }

  private func pendingDeletes(_ table: Table, among names: [String]? = nil) throws -> [String] {
    try db.query(
      """
      SELECT s.recordName FROM \(names == nil ? "syncRecords s" : "json_each(?) j CROSS JOIN syncRecords s ON s.recordName = j.value")
      WHERE s.recordType = ? AND s.pushedModifiedAt IS NOT NULL AND NOT EXISTS (SELECT 1 FROM \(table.rawValue) t WHERE t.id = s.recordName)
      """,
      (names.map { [JSONColumn.encode($0)] } ?? []) + [table.rawValue]
    ) { $0.text(0) }
  }

  package func modifiedAts(in table: Table) throws -> [String: Int64] {
    Dictionary(uniqueKeysWithValues: try db.query("SELECT id, modifiedAt FROM \(table.rawValue)") { ($0.text(0), $0.int(1)) })
  }

  package func systemFields(of recordName: String) throws -> Data? {
    guard let packed = try db.first("SELECT systemFields FROM syncRecords WHERE recordName = ?", [recordName], { $0.blobOrNil(0) }) ?? nil else { return nil }
    return SystemFields.unpack(packed)
  }

  package func syncedRecords() throws -> [String: (table: Table, pushed: Int64)] {
    var synced: [String: (table: Table, pushed: Int64)] = [:]
    let rows = try db.query("SELECT recordName, recordType, pushedModifiedAt FROM syncRecords WHERE pushedModifiedAt IS NOT NULL") {
      ($0.text(0), $0.text(1), $0.int(2))
    }
    for (name, type, pushed) in rows {
      if let table = Table(rawValue: type) { synced[name] = (table, pushed) }
    }
    return synced
  }

  /// 同步区从头扫一遍（CueSync 的 `ZonePuller.scan`）时，本机记着"云端有"的记录里哪些还没扫到，记在 `syncRecords.unseen`：
  /// 扫描要跨多次启动才走得完，扫到过哪些得落盘。扫到一条（`markSeen`）、云端确认过一条（`setMetadata`：拉到的、自己发上去的）就清掉它的；
  /// 扫完还标着的是云端已经没有的（`unseenRecords`）。
  /// 开始一遍：`marking` 时把记着"云端有"的都标上，否则只清掉上一遍留下的。交回记着"云端有"的条数。
  package func beginZoneScan(marking: Bool) throws -> Int {
    try write {
      try db.run("UPDATE syncRecords SET unseen = NULL WHERE unseen IS NOT NULL")
      if marking { try db.run("UPDATE syncRecords SET unseen = 1 WHERE pushedModifiedAt IS NOT NULL") }
      return try db.first("SELECT count(*) FROM syncRecords WHERE pushedModifiedAt IS NOT NULL") { Int($0.int(0)) } ?? 0
    }
  }

  package func markSeen(_ recordNames: [String]) throws {
    try write {
      try db.run("UPDATE syncRecords SET unseen = NULL WHERE unseen = 1 AND recordName IN (SELECT value FROM json_each(?))", [JSONColumn.encode(recordNames)])
    }
  }

  package func unseenRecords() throws -> [SyncKey] {
    try db.query("SELECT recordName, recordType FROM syncRecords WHERE unseen = 1 ORDER BY recordName") { ($0.text(0), $0.text(1)) }
      .compactMap { name, type in Table(rawValue: type).map { SyncKey(table: $0, id: name) } }
  }

  package func reserveForUpload(_ versions: [SyncRow]) throws -> Set<String> {
    let pushed = Dictionary(
      uniqueKeysWithValues: try db.query(
        "SELECT recordName, pushedModifiedAt FROM syncRecords WHERE recordName IN (SELECT value FROM json_each(?)) AND pushedModifiedAt IS NOT NULL",
        [JSONColumn.encode(versions.map(\.id))]) { ($0.text(0), $0.int(1)) })
    let accepted = Set(versions.filter { version in pushed[version.id].map { version.modifiedAt <= $0 } == true }.map(\.id))
    let deliveries = versions.filter { $0.table == .deliveryRequests && !accepted.contains($0.id) }
    guard !deliveries.isEmpty else { return accepted }
    return try write {
      var obsolete = accepted
      for version in deliveries {
        guard try db.first("SELECT 1 FROM deliveryRequests WHERE id = ? AND modifiedAt = ?", [version.id, version.modifiedAt], { _ in true }) != nil else {
          obsolete.insert(version.id)
          continue
        }
        try noteSentVersions([version])
      }
      return obsolete
    }
  }

  package func noteSent(_ versions: [SyncRow]) throws {
    try write { try noteSentVersions(versions) }
  }

  /// `sentDigests`：本机发出、还没见到落在服务器上的各版指纹，按发出先后排；拉到或回复里带回的版本在里面就是本机的回声（`applyVersion`）。
  /// 同一版再发移到末尾。
  private func noteSentVersions(_ versions: [SyncRow]) throws {
    for version in versions {
      let digest = try version.digest()
      try setSentDigests(version.table, version.id, try sentDigests(of: version.id).filter { $0 != digest } + [digest])
    }
  }

  func sentDigests(of recordName: String) throws -> [Int64] {
    JSONColumn.decodeList(Int64.self, from: try db.first("SELECT sentDigests FROM syncRecords WHERE recordName = ?", [recordName]) { $0.textOrNil(0) } ?? nil)
  }

  /// 本机发出的这一版落在了服务器上：它和比它先发的都不会再作为回声到来（先发的要么已在服务器上被它盖过，要么带着旧版本号会被拒），从 `sentDigests` 里去掉。
  /// 不在里面就不动：不是本机发的，在路上的发送还可能落下。
  func confirmSent(_ table: Table, _ recordName: String, digest: Int64, among sent: [Int64]) throws {
    guard let index = sent.firstIndex(of: digest) else { return }
    try setSentDigests(table, recordName, Array(sent[(index + 1)...]))
  }

  /// 空了存 NULL：`removeUnstartedDelivery` 以 `sentDigests IS NOT NULL` 认"发出过、还没确认"。
  private func setSentDigests(_ table: Table, _ recordName: String, _ digests: [Int64]) throws {
    try db.run(
      """
      INSERT INTO syncRecords (recordName, recordType, sentDigests) VALUES (?, ?, ?)
      ON CONFLICT(recordName) DO UPDATE SET sentDigests = excluded.sentDigests
      """, [recordName, table.rawValue, JSONColumn.encodeList(digests)])
  }

  package func markPushed(_ pushed: [(row: SyncRow, systemFields: Data, serverAt: Date?)]) throws {
    guard !pushed.isEmpty else { return }
    let messages = JSONColumn.encode(pushed.filter { $0.row.table == .piMessages }.map(\.row.id))
    try write {
      for (row, systemFields, serverAt) in pushed {
        try confirmSent(row.table, row.id, digest: row.digest(), among: sentDigests(of: row.id))
        // 回复晚于拉取：拉取已记下服务器上更新的一版（别处改的），不退回这一版的系统字段，否则本机那行又成了待推送、推了必冲突。
        let known = try db.first("SELECT pushedModifiedAt FROM syncRecords WHERE recordName = ?", [row.id]) { $0.intOrNil(0) } ?? nil
        if known.map({ $0 <= row.modifiedAt }) ?? true { try setMetadata(row, systemFields, pushed: row.modifiedAt) }
        if row.table == .deliveryRequests, let serverAt {
          try db.run("UPDATE deliveryRequests SET serverAt = ? WHERE id = ? AND serverAt IS NULL", [serverAt, row.id])
        }
        if Table.notifyFlagged.contains(row.table), let sent = row.fields["notify"], sent != .null {
          try db.run("UPDATE \(row.table.rawValue) SET notify = NULL WHERE id = ? AND notify = ?", [row.id, sent])
        }
      }
      let deliveries = try db.query(
        "SELECT deliveryID FROM piMessages WHERE id IN (SELECT value FROM json_each(?)) AND deliveryID IS NOT NULL", [messages]) { $0.uuid(0) }
      try removeExpiredDeliveries(among: Set(deliveries), at: timing.now())
    }
  }

  package func dropSyncMetadata(_ recordNames: [String]) throws {
    guard !recordNames.isEmpty else { return }
    try write {
      for name in recordNames { try db.run("DELETE FROM syncRecords WHERE recordName = ?", [name]) }
    }
  }

  package func syncState(_ key: String) throws -> Data? {
    try db.first("SELECT value FROM syncState WHERE key = ?", [key]) { $0.blobOrNil(0) } ?? nil
  }

  package func setSyncState(_ key: String, _ value: Data?) throws { try setSyncState([key: value]) }

  /// 几项一起换：要么都换了，要么都没换。
  package func setSyncState(_ values: [String: Data?]) throws {
    try write {
      for (key, value) in values {
        if let value {
          try db.run("INSERT INTO syncState (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", [key, value])
        } else {
          try db.run("DELETE FROM syncState WHERE key = ?", [key])
        }
      }
    }
  }

  package func resetSyncMetadata() throws {
    try write {
      try db.run("DELETE FROM syncRecords")
      try db.run("DELETE FROM syncState WHERE key NOT LIKE 'capture:%'")
    }
  }

  /// 清空这台设备上的内容：同步的各表、只在本机的项目文件夹绑定与 Cue 记忆的摘要、同步记账，附件（备份与缓存）一并删；留一个空的默认项目，照新装的样子。
  /// 删完整理库文件（VACUUM、截断 WAL）：删掉的行不留在空闲页与日志里。各家 Agent 的会话索引（`piSessions`）是从它们自己的文件读的，不在其中。
  /// "删除全部数据"与"用云端数据替换本机"都走这里。
  public func eraseContents() throws {
    try write {
      for table in Table.synced { try db.run("DELETE FROM \(table.rawValue)") }
      for table in [Table.projectDirectories, .cueSummaries, .syncRecords] { try db.run("DELETE FROM \(table.rawValue)") }
      try db.run("DELETE FROM syncState")
      try db.exec(Schema.defaultProject)
      try files.removeAll()
    }
    try db.exec("INSERT INTO searchIndex(searchIndex) VALUES('optimize'); VACUUM; PRAGMA wal_checkpoint(TRUNCATE);")
  }
}
