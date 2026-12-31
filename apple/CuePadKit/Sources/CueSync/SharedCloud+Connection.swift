import CloudKit
import Foundation
import SQLite3

#if DEBUG
extension SharedCloud {
  final class Connection {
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
        CREATE TABLE IF NOT EXISTS requests (t REAL NOT NULL, pid INTEGER NOT NULL, kind TEXT NOT NULL, result TEXT NOT NULL, wait REAL, drawn REAL, done REAL, landed REAL, names TEXT, bytes INTEGER);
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
#endif
