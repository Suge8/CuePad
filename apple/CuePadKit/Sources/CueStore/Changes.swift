import SQLite3

/// 一个写事务改动的行：每张表插入或更新过的 rowid，以及删过行的表。由 SQLite 的 update hook 记下（含触发器引起的改动）。
/// `inserted` 是插过行的表，`updated` 是更新里值真变了的列（`trackChangedColumns` 装的触发器记下）。
struct Changes {
  var rows: [String: Set<Int64>] = [:]
  var deleted: [String: Set<Int64>] = [:]
  var inserted: Set<String> = []
  var updated: [String: Set<String>] = [:]

  var deletedFrom: Set<String> { Set(deleted.keys) }
  var tables: Set<String> { deletedFrom.union(rows.keys) }

  /// 读了这张表的 `columns` 这几列的读取会不会因这次提交变：增删行一律算；只有更新时，看值真变了的列与读的列有没有交集。
  func touches(_ table: Table, columns: Set<String>) -> Bool {
    let name = table.rawValue
    if deleted[name] != nil || inserted.contains(name) { return true }
    guard rows[name] != nil else { return false }
    return updated[name].map { !$0.isDisjoint(with: columns) } ?? true
  }

  /// 同上，只读了这几行的：删了其中的、改了其中的才算。
  func touches(_ table: Table, columns: Set<String>, within read: Set<Int64>) -> Bool {
    let name = table.rawValue
    if deleted[name]?.contains(where: read.contains) == true { return true }
    return rows[name]?.contains(where: read.contains) == true && touches(table, columns: columns)
  }

  func touches(_ reads: Reads) -> Bool { reads.contains { touches($0.key, columns: $0.value) } }

  /// 这几列变过的行，连同删了的。
  func touched(_ table: Table, columns: Set<String>) -> Set<Int64> {
    let name = table.rawValue
    return (deleted[name] ?? []).union(touches(table, columns: columns) ? rows[name] ?? [] : [])
  }

  mutating func formUnion(_ other: Changes) {
    rows.merge(other.rows) { $0.union($1) }
    deleted.merge(other.deleted) { $0.union($1) }
    inserted.formUnion(other.inserted)
    updated.merge(other.updated) { $0.union($1) }
  }
}

/// 库的某一版，SQLite 自己认的快照号。两份相等：其间没有谁提交过，不论哪个进程。
struct Revision: Equatable, Sendable {
  private let snapshot: sqlite3_snapshot

  /// 预写日志刚清空、还没有人再写过时，SQLite 说不出是哪一版。
  init?(_ handle: OpaquePointer?) {
    var made: UnsafeMutablePointer<sqlite3_snapshot>?
    guard sqlite3_snapshot_get(handle, "main", &made) == SQLITE_OK, let made else { return nil }
    defer { sqlite3_snapshot_free(made) }
    snapshot = made.pointee
  }

  static func == (one: Revision, other: Revision) -> Bool {
    var (one, other) = (one.snapshot, other.snapshot)
    return sqlite3_snapshot_cmp(&one, &other) == 0
  }
}
