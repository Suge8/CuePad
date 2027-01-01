import Foundation

/// 一次读取读到的表与列（授权回调报的；只数行、不取值的表，如 `count(*)`，报的列是空串）。
typealias Reads = [Table: Set<String>]

/// 一次读取靠什么：读了哪些表与列、哪些只按行读了几行、到几点就不作数，连同问过的每一句。
struct Basis: Sendable {
  var reads: Reads = [:]
  var scopes: [Table: [RowScope]] = [:]
  var expiry: Date?
  var answers = Answers()
  /// 有一句读了认不出改没改的（`SQLite.Compiled.opaque`）
  var opaque = false

  mutating func expire(at date: Date) { expiry = min(expiry ?? date, date) }

  /// 里面有一段靠着 `part`
  mutating func rest(on part: Basis) {
    reads.merge(part.reads) { $0.union($1) }
    scopes.merge(part.scopes, uniquingKeysWith: +)
    part.expiry.map { expire(at: $0) }
    opaque = opaque || part.opaque
  }
}

/// 一次读取问过库的每一句：读出了什么、靠哪些表与列。接着它再读时，靠的都没变的原样交回，不再跑（`SQLite.tracking`）。
struct Answers: Sendable {
  struct Question: Hashable, Sendable {
    let sql: String
    let arguments: [SQLValue]
    let result: ObjectIdentifier
  }

  struct Answer: Sendable {
    let rows: any Sendable
    let reads: Reads
    /// 其中只读了这几行的表（`SQLite.reading(_:within:)`）
    let within: [Table: Set<Int64>]
  }

  /// 按行取过的（`SQLite.rows`）：`rows` 是 `[行号: 解出来的]`
  struct Fetched: Sendable {
    let rows: any Sendable
    let reads: Reads
  }

  /// 自成一段的（`CueStore.part`）：拼好的样子，连同它靠什么
  struct Part: Sendable {
    let value: any Sendable
    let basis: Basis
  }

  var known: [Question: Answer] = [:]
  var fetched: [Question: Fetched] = [:]
  var parts: [ObjectIdentifier: Part] = [:]
}

extension SQLite {
  typealias Earlier = (answers: Answers, since: Changes)

  final class Tracking {
    var basis = Basis()
    /// 眼下只读这几行的表（`reading`）
    var within: [Table: Set<Int64>] = [:]
    let earlier: Earlier?

    init(after earlier: Earlier?) { self.earlier = earlier }
  }

  /// `earlier`：接着哪一次读，与那之后库里改了什么。
  func tracking<T>(after earlier: Earlier? = nil, _ body: () throws -> T) rethrows -> (value: T, basis: Basis) {
    let tracking = Tracking(after: earlier), outer = tracked
    tracked = tracking
    defer { tracked = outer }
    return (try body(), tracking.basis)
  }

  /// `map` 只看这一行与 `arguments`：观察接着上一次重读时，这一句读过的没变就交回上次取出的，不再跑它（`tracking`）。
  func query<T: Sendable>(_ sql: String, _ arguments: [any SQLBindable] = [], _ map: @Sendable (Row) throws -> T) throws -> [T] {
    let arguments = arguments.map(\.sqlValue)
    guard let tracked else { return try run(sql, arguments, map).rows }
    let question = Answers.Question(sql: sql, arguments: arguments, result: ObjectIdentifier(T.self))
    let answer: Answers.Answer
    if let known = tracked.basis.answers.known[question] {
      answer = known
    } else if let earlier = tracked.earlier, let kept = earlier.answers.known[question], stands(kept, within: tracked.within, after: earlier.since) {
      answer = kept
      tracked.basis.answers.known[question] = kept
    } else {
      let (rows, compiled) = try run(sql, arguments, map)
      answer = Answers.Answer(rows: rows, reads: compiled.reads, within: tracked.within)
      if compiled.opaque { tracked.basis.opaque = true } else { tracked.basis.answers.known[question] = answer }
    }
    tracked.basis.reads.merge(answer.reads) { $0.union($1) }
    return answer.rows as! [T]
  }

  private func stands(_ answer: Answers.Answer, within: [Table: Set<Int64>], after changes: Changes) -> Bool {
    !answer.reads.contains { table, columns in
      if let rows = within[table], rows == answer.within[table] { changes.touches(table, columns: columns, within: rows) } else {
        changes.touches(table, columns: columns)
      }
    }
  }

  func first<T: Sendable>(_ sql: String, _ arguments: [any SQLBindable] = [], _ map: @Sendable (Row) throws -> T) throws -> T? {
    try query(sql, arguments, map).first
  }

  /// 按行号取几行，照给的次序，没有的略过。接着上一次重读时，没变过的行原样交回，只取变过的与没取过的，一句取完。
  func rows<T: Sendable>(_ ids: [Int64], of table: Table, selecting columns: String, _ map: @Sendable (Row) throws -> T) throws -> [T] {
    guard !ids.isEmpty else { return [] }
    let question = Answers.Question(
      sql: "SELECT \(columns), rowid FROM \(table.rawValue) WHERE rowid IN (SELECT value FROM json_each(?))", arguments: [], result: ObjectIdentifier(T.self))
    var rows: [Int64: T] = [:], reads: Reads = [:], keeps = true
    if let asked = tracked?.basis.answers.fetched.removeValue(forKey: question) { (rows, reads) = (asked.rows as! [Int64: T], asked.reads) }
    if let earlier = tracked?.earlier, let kept = earlier.answers.fetched[question],
      !kept.reads.contains(where: { $0 != table && earlier.since.touches($0, columns: $1) }) {
      let known = kept.rows as! [Int64: T], stale = earlier.since.touched(table, columns: kept.reads[table] ?? [])
      for id in ids where rows[id] == nil && !stale.contains(id) { rows[id] = known[id] }
      reads = kept.reads
    }
    let missing = ids.filter { rows[$0] == nil }
    if !missing.isEmpty {
      let (fresh, compiled) = try run(question.sql, [.text(CueStore.idList(missing))]) { ($0.int($0.count - 1), try map($0)) }
      for (id, row) in fresh { rows[id] = row }
      (reads, keeps) = (compiled.reads, !compiled.opaque)
    }
    if keeps { tracked?.basis.answers.fetched[question] = Answers.Fetched(rows: rows, reads: reads) } else { tracked?.basis.opaque = true }
    tracked?.basis.reads.merge(reads) { $0.union($1) }
    return ids.compactMap { rows[$0] }
  }

  func untracked<T>(_ table: Table, _ body: () throws -> T) rethrows -> T {
    let had = tracked?.basis.reads[table]
    defer { tracked?.basis.reads[table] = had }
    return try body()
  }

  /// 照常读，但 `body` 只读这张表的这几行：交回读到的是哪些列，不记进这次读取，调用处按行另记（`CueStore.narrow`）。
  func reading<T>(_ table: Table, within rows: Set<Int64>, _ body: () throws -> T) rethrows -> (value: T, columns: Set<String>) {
    let had = tracked?.basis.reads[table], outer = tracked?.within[table]
    tracked?.basis.reads[table] = nil
    tracked?.within[table] = rows
    defer {
      tracked?.basis.reads[table] = had
      tracked?.within[table] = outer
    }
    let value = try body()
    return (value, tracked?.basis.reads[table] ?? [])
  }
}
