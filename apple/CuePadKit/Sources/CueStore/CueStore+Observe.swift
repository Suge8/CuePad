import Foundation

extension CueStore {
  public nonisolated func observe<T: Sendable & Equatable>(
    after initial: T? = nil, _ read: @escaping @Sendable (isolated CueStore) throws -> T
  ) -> AsyncThrowingStream<T, Error> {
    observe(read, reading: [:], scopes: [:], since: nil, last: initial, expiry: nil) { value, _, _ in value }
  }

  public nonisolated func observe<T: Sendable & Equatable>(
    from snapshot: Snapshot<T>, _ read: @escaping @Sendable (isolated CueStore) throws -> T
  ) -> AsyncThrowingStream<T, Error> {
    observe(read, reading: snapshot.reads, scopes: snapshot.scopes, since: snapshot.version, last: snapshot.value, expiry: snapshot.expiry) { value, _, _ in value }
  }

  /// 同 `observe`，每次读出带上它新反映的最早一次提交（`Observed.commit`）与读之前数到的提交号（`Observed.version`）。
  public nonisolated func observeCommits<T: Sendable & Equatable>(
    from snapshot: Snapshot<T>?, _ read: @escaping @Sendable (isolated CueStore) throws -> T
  ) -> AsyncThrowingStream<Observed<T>, Error> {
    observe(
      read, reading: snapshot?.reads ?? [:], scopes: snapshot?.scopes ?? [:], since: snapshot?.version, last: snapshot?.value, expiry: snapshot?.expiry,
      deliver: Observed.init)
  }

  /// 本进程到此刻数到的提交号：本进程的每次写入、收到的每次别的进程写入通知各数一次。
  public nonisolated var commits: Int { subscriptions.commits }

  @MainActor
  public func snapshot<T: Sendable>(_ read: @Sendable (isolated CueStore) throws -> T) throws -> Snapshot<T> {
    let since = subscriptions.commits
    let (value, reads, scopes, expiry) = try reader!.assumeIsolated { try $0.tracked(read) }
    return Snapshot(value: value, reads: reads, scopes: scopes, version: since, expiry: expiry)
  }

  private nonisolated func observe<T: Sendable & Equatable, Delivery: Sendable>(
    _ read: @escaping @Sendable (isolated CueStore) throws -> T, reading reads: Reads, scopes: [Table: [RowScope]], since: Int?, last initial: T?,
    expiry firstExpiry: Date?, deliver: @escaping @Sendable (T, Int, Int) -> Delivery
  ) -> AsyncThrowingStream<Delivery, Error> {
    AsyncThrowingStream { continuation in
      let (signals, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
      let (subscriptions, rereader) = (self.subscriptions, self.rereader!)
      let task = Task {
        let token = subscriptions.add(signal)
        var timer: (due: Date, task: Task<Void, Never>)?
        defer {
          timer?.task.cancel()
          subscriptions.remove(token)
        }
        let timing = self.timing
        // 到期时刻没变就留着原来的计时：取消了的 Task.sleep 要到原定时刻才放掉它的派发计时器，
        // 每次重读都取消重建，流式写入时每秒留下几个挂到到期（常是几分钟后）才释放的计时器。
        // 等到 now 过了到期才发信号，重读就不会再交回同一个到期时刻、让留着的计时器空等。
        func schedule(_ expiry: Date?) {
          guard expiry != timer?.due else { return }
          timer?.task.cancel()
          timer = expiry.map { due in
            (due, Task {
              while timing.now() < due {
                guard (try? await timing.sleepUntil(due)) != nil else { return }
              }
              signal.yield()
            })
          }
        }
        func settle(_ reads: Reads, _ scopes: [Table: [RowScope]], since before: Int) async {
          let touched = if let missed = subscriptions.settle(token, reading: reads, scopes: scopes, since: before) {
            await rereader.firstTouching(missed, reading: reads, scopes: scopes)
          } else {
            before + 1
          }
          if let touched { subscriptions.wake([token], at: touched) }
        }
        if let since { await settle(reads, scopes, since: since) } else { signal.yield() }
        schedule(firstExpiry)
        // 到期计时按时长睡：系统改了钟、换了时区或日子，原定的那一觉对不上墙钟，叫醒重读一遍（读取会按新的此刻交回新的到期）
        let clockChanges = [Notification.Name.NSCalendarDayChanged, .NSSystemClockDidChange, .NSSystemTimeZoneDidChange].map { name in
          let posted = NotificationCenter.default.notifications(named: name)
          return Task { for await _ in posted { signal.yield() } }
        }
        defer { for change in clockChanges { change.cancel() } }
        var backoff = Self.firstRetry
        var earlier = since.map { EarlierRead(scopes: scopes, version: $0, subscriptions: subscriptions) }
        do {
          var last = initial
          var retried: Int?
          for await _ in signals {
            // 提交落库之后才数号：重读可能读到刚落库、还没数到的提交，它的号最小是 before + 1；没有提交叫醒的重读（到期、第一次）按它算。
            let (before, woken) = subscriptions.take(token)
            let commit = min(retried ?? .max, woken ?? before + 1)
            let (next, reads, scopes, expiry): (T, Reads, [Table: [RowScope]], Date?)
            do {
              (next, reads, scopes, expiry) = try await rereader.tracked(read, after: earlier)
            } catch let error as SQLiteError where error.isTransient {
              retried = commit
              try? await timing.sleep(backoff)
              signal.yield()
              backoff = min(backoff * 2, Self.lastRetry)
              continue
            }
            backoff = Self.firstRetry
            retried = nil
            earlier = EarlierRead(scopes: scopes, version: before, subscriptions: subscriptions)
            await settle(reads, scopes, since: before)
            schedule(expiry)
            if next == last { continue }
            last = next
            continuation.yield(deliver(next, commit, before))
          }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in
        signal.finish()
        task.cancel()
      }
    }
  }

  static let firstRetry: Duration = .milliseconds(200)
  static let lastRetry: Duration = .seconds(10)

  private func tracked<T>(_ read: (isolated CueStore) throws -> T, after earlier: EarlierRead? = nil) throws -> (T, Reads, [Table: [RowScope]], Date?) {
    try db.exec("BEGIN")
    defer { try? db.exec("COMMIT") }
    readExpiry = nil
    readScopes = [:]
    readAfter = earlier
    defer { (readScopes, readAfter) = (nil, nil) }
    let (value, reads) = try db.tracking { try read(self) }
    return (value, reads, readScopes ?? [:], readExpiry)
  }

  /// `keeps`：接着上一次读时，这几行没变就交回上次读出的那一份，不再读。
  @discardableResult
  func narrow<T: Sendable>(
    _ table: Table, column: String, candidates: String, arguments: [any SQLBindable] = [], to includes: @escaping @Sendable (String) -> Bool,
    keeps: Bool = false, _ body: (Set<Int64>) throws -> T
  ) throws -> T {
    let rows = try db.untracked(table) {
      Set(try db.query("SELECT rowid, \(column) FROM \(table.rawValue) WHERE \(candidates)", arguments) { ($0.int(0), $0.text(1)) }
        .filter { includes($0.1) }.map(\.0))
    }
    let arguments = arguments.map(\.sqlValue)
    if keeps, let scope = readAfter?.scopes[table]?.first(where: { $0.column == column && $0.candidates == candidates && $0.arguments == arguments && $0.rows == rows }),
      let kept = scope.kept as? T, let since = readAfter?.commits, !since.contains(where: { $0.changes.map { alters(table, $0, scope) } ?? $0.tables.contains(table) }) {
      readScopes?[table, default: []].append(scope)
      return kept
    }
    let (value, columns) = try db.reading(table) { try body(rows) }
    readScopes?[table, default: []].append(
      RowScope(
        column: column, candidates: candidates, arguments: arguments, includes: includes, rows: rows, columns: columns.union([column]), kept: keeps ? value : nil))
    return value
  }

  /// 一张表可以既在 `narrow` 里按行读、又在外面按列读：两样各自算，哪样碰上都重读。
  func touches(_ tables: Set<Table>, _ changes: Changes, reading: Reads, scopes: [Table: [RowScope]]) -> Bool {
    tables.contains { table in
      reading[table].map { changes.touches(table, columns: $0) } == true || scopes[table]?.contains { touches(table, changes, $0) } == true
    }
  }

  private func firstTouching(_ commits: [Subscriptions.Commit], reading: Reads, scopes: [Table: [RowScope]]) -> Int? {
    commits.first { commit in
      guard let changes = commit.changes else { return commit.tables.contains { reading[$0] != nil || scopes[$0] != nil } }
      return touches(commit.tables, changes, reading: reading, scopes: scopes)
    }?.number
  }

  private func touches(_ table: Table, _ changes: Changes, _ scope: RowScope) -> Bool {
    if alters(table, changes, scope) { return true }
    let entering = (changes.rows[table.rawValue] ?? []).subtracting(scope.rows)
    guard !entering.isEmpty else { return false }
    let values = try? db.query(
      "SELECT \(scope.column) FROM \(table.rawValue) WHERE rowid IN (SELECT value FROM json_each(?)) AND (\(scope.candidates))",
      [JSONColumn.encode(entering.sorted())] + scope.arguments) { $0.text(0) }
    return values.map { $0.contains(where: scope.includes) } ?? true
  }

  private func alters(_ table: Table, _ changes: Changes, _ scope: RowScope) -> Bool {
    if !scope.rows.isDisjoint(with: changes.deleted[table.rawValue] ?? []) { return true }
    return !scope.rows.isDisjoint(with: changes.rows[table.rawValue] ?? []) && changes.touches(table, columns: scope.columns)
  }

  func expire(at date: Date) { readExpiry = min(readExpiry ?? date, date) }

}

/// 一次读出与它新反映的最早一次提交（`CueStore.commits` 的号）：比上一次交出的读出多出的变化，都来自号不小于它的提交。
public struct Observed<Value: Sendable>: Sendable {
  public let value: Value
  public let commit: Int
  /// 读之前本进程数到的提交号：这份读出至少反映到这里（同 `Snapshot.version`）
  public let version: Int
}

public struct Snapshot<Value: Sendable>: Sendable {
  /// 不是从库里读出的一份：接着它观察时从头读一遍。
  public init(unread value: Value) {
    self.init(value: value, reads: [:], scopes: [:], version: -1, expiry: nil)
  }

  init(value: Value, reads: Reads, scopes: [Table: [RowScope]], version: Int, expiry: Date?) {
    (self.value, self.reads, self.scopes, self.version, self.expiry) = (value, reads, scopes, version, expiry)
  }

  public let value: Value
  let reads: Reads
  let scopes: [Table: [RowScope]]
  /// 读的那一刻本进程数到的提交号（`commits`）
  public let version: Int
  let expiry: Date?
}

struct RowScope: Sendable {
  let column: String
  let candidates: String
  let arguments: [SQLValue]
  let includes: @Sendable (String) -> Bool
  let rows: Set<Int64>
  /// 读这几行时读了哪些列（含按它认行的那一列）：这几行只有别的列变了不醒。
  let columns: Set<String>
  let kept: (any Sendable)?
}

/// 接着读的上一次：它读出时数到的提交号与读取范围。
struct EarlierRead: Sendable {
  let scopes: [Table: [RowScope]]
  let version: Int
  let subscriptions: Subscriptions

  /// 先读过库（读事务定在哪一刻）再问，那一刻读得到的提交才都在里面。
  var commits: [Subscriptions.Commit]? { subscriptions.changes(after: version) }
}
