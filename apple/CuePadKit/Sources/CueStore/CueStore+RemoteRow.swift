import Foundation

/// 同步来的一行怎么写进库：落库的每条路都经过这里，没变的不写。
extension CueStore {
  func readSyncRow(_ table: Table, _ id: String) throws -> SyncRow? {
    let columns = table.columns
    return try db.first(
      "SELECT \(columns.joined(separator: ", ")) FROM \(table.rawValue) WHERE id = ?", [id]
    ) { row in
      SyncRow(table: table, fields: Dictionary(uniqueKeysWithValues: columns.enumerated().map { ($1, row.value(Int32($0))) }))
    }
  }

  /// `server`：服务器上现在的那一版（拉到的、或本机推上去被收下的），它的内容记成 `syncedBody`、`syncedPinned`。记着的已经是这一版就不写。
  func setMetadata(_ server: SyncRow, _ systemFields: Data, pushed: Int64) throws {
    let content = server.cardContent
    try db.run(
      """
      INSERT INTO syncRecords (recordName, recordType, systemFields, pushedModifiedAt, syncedBody, syncedPinned) VALUES (?, ?, ?, ?, ?, ?)
      ON CONFLICT(recordName) DO UPDATE SET systemFields = excluded.systemFields, pushedModifiedAt = excluded.pushedModifiedAt, unseen = NULL,
        syncedBody = excluded.syncedBody, syncedPinned = excluded.syncedPinned
      WHERE systemFields IS NOT excluded.systemFields OR pushedModifiedAt IS NOT excluded.pushedModifiedAt OR unseen IS NOT NULL
        OR syncedBody IS NOT excluded.syncedBody OR syncedPinned IS NOT excluded.syncedPinned
      """, [server.id, server.table.rawValue, SystemFields.pack(systemFields), pushed, content?.body, content?.pinned])
  }

  func fill(_ columns: Set<String>, from remote: SyncRow) throws {
    let given = columns.sorted().filter { (remote.fields[$0] ?? .null) != .null }
    guard !given.isEmpty else { return }
    try copyingRemote {
      try db.run(
        """
        UPDATE \(remote.table.rawValue) SET \(given.map { "\($0) = COALESCE(\($0), ?)" }.joined(separator: ", "))
        WHERE id = ? AND (\(given.map { "\($0) IS NULL" }.joined(separator: " OR ")))
        """,
        given.map { remote.fields[$0] ?? .null } + [.text(remote.id)])
    }
  }

  /// `local`：本机现在的那一行，没有是 nil。只写与它不同的列：SQLite 把写到的列所在的索引都重写一遍，哪怕值没变，
  /// 整行写的话，在跑的会话走一步只变三列也要连带重写十个索引。
  func overwrite(_ row: SyncRow, over local: SyncRow?) throws {
    guard let local else {
      let columns = row.table.columns
      return try copyingRemote { try db.run(Self.upsertSQL(row.table, columns), columns.map { row.fields[$0] ?? .null }) }
    }
    let changed = row.table.columns.filter { (row.fields[$0] ?? .null) != (local.fields[$0] ?? .null) }
    guard !changed.isEmpty else { return }
    try copyingRemote {
      try db.run(
        "UPDATE \(row.table.rawValue) SET \(changed.map { "\($0) = ?" }.joined(separator: ", ")) WHERE id = ?",
        changed.map { row.fields[$0] ?? .null } + [.text(row.id)])
    }
  }

  /// 服务器上的一版照本机的规矩落：推送标志只给服务器的订阅看，最早没有 `agent` 这一栏的会话都是 Pi 的。
  static func incoming(_ remote: SyncRow) -> SyncRow {
    var remote = remote
    if Table.notifyFlagged.contains(remote.table) { remote.fields["notify"] = .null }
    if remote.table == .piSessionStates, (remote.fields["agent"] ?? .null) == .null { remote.fields["agent"] = .text(AgentKind.pi.rawValue) }
    return remote
  }
}
