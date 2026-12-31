import Foundation

extension CueStore {
  public nonisolated func observe<T: Sendable & Equatable>(
    after initial: T? = nil, _ read: @escaping @Sendable (isolated CueStore) throws -> T
  ) -> AsyncThrowingStream<T, Error> {
    let observation = Observation(of: self, read, last: initial)
    return AsyncThrowingStream { try await observation.next()?.value }
  }

  public nonisolated func observe<T: Sendable & Equatable>(
    from snapshot: Snapshot<T>, _ read: @escaping @Sendable (isolated CueStore) throws -> T
  ) -> AsyncThrowingStream<T, Error> {
    let observation = Observation(of: self, read, from: snapshot)
    return AsyncThrowingStream { try await observation.next()?.value }
  }

  /// 同 `observe`，每次读出带上它新反映的最早一次提交（`Observed.commit`）与读之前数到的提交号（`Observed.version`）。
  public nonisolated func observeCommits<T: Sendable & Equatable>(
    from snapshot: Snapshot<T>?, _ read: @escaping @Sendable (isolated CueStore) throws -> T
  ) -> AsyncThrowingStream<Observed<T>, Error> {
    let observation = Observation(of: self, read, from: snapshot)
    return AsyncThrowingStream { try await observation.next() }
  }

  /// 本进程到此刻数到的提交号：本进程的每次写入、收到的每次别的进程写入通知各数一次。
  public nonisolated var commits: Int { subscriptions.commits }

  @MainActor
  public func snapshot<T: Sendable>(_ read: @Sendable (isolated CueStore) throws -> T) throws -> Snapshot<T> {
    let since = subscriptions.commits
    let (value, reads, scopes, expiry) = try reader!.assumeIsolated { try $0.tracked(read) }
    return Snapshot(value: value, reads: reads, scopes: scopes, version: since, expiry: expiry)
  }

  fileprivate func tracked<T>(_ read: (isolated CueStore) throws -> T, after earlier: EarlierRead? = nil) throws -> (T, Reads, [Table: [RowScope]], Date?) {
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

  fileprivate func firstTouching(_ commits: [Subscriptions.Commit], reading: Reads, scopes: [Table: [RowScope]]) -> Int? {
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

/// 一路观察。取的人来要下一份（`next`）才读：它忙的时候不替它一份接一份读好排着，忙完取到的就是最新那份。
/// 排着的话，忙着的主线程还要把过时的一份份画完才轮到最新的（每份忙 100 毫秒时连写 40 次，晚 3.8 秒），六千条的会话每份又占十几 MB。
/// 没有人再取（循环退出、任务取消）时它跟着释放，订阅与计时一起撤。
private actor Observation<T: Sendable & Equatable> {
  private let read: @Sendable (isolated CueStore) throws -> T
  /// 接着它观察的那一份；接上就放掉
  private var start: Snapshot<T>?
  private let subscriptions: Subscriptions
  private let rereader: CueStore
  private let timing: Timing
  private let signals: AsyncStream<Void>
  private let signal: AsyncStream<Void>.Continuation
  private var token: UUID?
  private var last: T?
  private var earlier: EarlierRead?
  private var expiry: (due: Date, timer: Task<Void, Never>)?
  private var clockChanges: [Task<Void, Never>] = []
  private var backoff = Observation.firstRetry
  /// 读到暂时性错误、还没读成的那几次提交里最早的一次
  private var retried: Int?

  private static var firstRetry: Duration { .milliseconds(200) }
  private static var lastRetry: Duration { .seconds(10) }

  init(of store: CueStore, _ read: @escaping @Sendable (isolated CueStore) throws -> T, from start: Snapshot<T>? = nil, last: T? = nil) {
    (self.read, self.start, self.last) = (read, start, start?.value ?? last)
    (subscriptions, rereader, timing) = (store.subscriptions, store.rereader!, store.timing)
    (signals, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
  }

  deinit {
    expiry?.timer.cancel()
    for change in clockChanges { change.cancel() }
    if let token { subscriptions.remove(token) }
  }

  /// 取消之后什么都不交：取的人已经走了，迟到的一份会盖掉接着来的那一路，迟到的错误会报到不相干的地方。
  func next() async throws -> Observed<T>? {
    do {
      let next = try await advance()
      return Task.isCancelled ? nil : next
    } catch where Task.isCancelled {
      return nil
    }
  }

  private func advance() async throws -> Observed<T>? {
    let token = if let token { token } else { await begin() }
    for await _ in signals {
      // 提交落库之后才数号：重读可能读到刚落库、还没数到的提交，它的号最小是 before + 1；没有提交叫醒的重读（到期、第一次）按它算
      let (before, woken) = subscriptions.take(token)
      let commit = min(retried ?? .max, woken ?? before + 1)
      let (value, reads, scopes, due): (T, Reads, [Table: [RowScope]], Date?)
      do {
        (value, reads, scopes, due) = try await rereader.tracked(read, after: earlier)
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
      await settle(token, reads, scopes, since: before)
      schedule(due)
      if value == last { continue }
      last = value
      return Observed(value: value, commit: commit, version: before)
    }
    return nil
  }

  private func begin() async -> UUID {
    let token = subscriptions.add(signal)
    self.token = token
    if let start {
      earlier = EarlierRead(scopes: start.scopes, version: start.version, subscriptions: subscriptions)
      await settle(token, start.reads, start.scopes, since: start.version)
      schedule(start.expiry)
      self.start = nil
    } else {
      signal.yield()
    }
    // 到期计时按时长睡：系统改了钟、换了时区或日子，原定的那一觉对不上墙钟，叫醒重读一遍（读取会按新的此刻交回新的到期）
    clockChanges = [Notification.Name.NSCalendarDayChanged, .NSSystemClockDidChange, .NSSystemTimeZoneDidChange].map { [signal] name in
      let posted = NotificationCenter.default.notifications(named: name)
      return Task { for await _ in posted { signal.yield() } }
    }
    return token
  }

  /// 换上这次的读取范围；读的那一刻之后、换上之前落的提交没按它认过，这里认。
  private func settle(_ token: UUID, _ reads: Reads, _ scopes: [Table: [RowScope]], since before: Int) async {
    let touched = if let missed = subscriptions.settle(token, reading: reads, scopes: scopes, since: before) {
      await rereader.firstTouching(missed, reading: reads, scopes: scopes)
    } else {
      before + 1
    }
    if let touched { subscriptions.wake([token], at: touched) }
  }

  /// 到期时刻没变就留着原来的计时：取消了的 Task.sleep 要到原定时刻才放掉它的派发计时器，
  /// 每次重读都取消重建，流式写入时每秒留下几个挂到到期（常是几分钟后）才释放的计时器。
  /// 等到 now 过了到期才发信号，重读就不会再交回同一个到期时刻、让留着的计时器空等。
  private func schedule(_ due: Date?) {
    guard due != expiry?.due else { return }
    expiry?.timer.cancel()
    expiry = due.map { due in
      (due, Task { [signal, timing] in
        while timing.now() < due {
          guard (try? await timing.sleepUntil(due)) != nil else { return }
        }
        signal.yield()
      })
    }
  }
}

/// 一次读出与它新反映的最早一次提交（`CueStore.commits` 的号）：比上一次交出的读出多出的变化，都来自号不小于它的提交。
public struct Observed<Value: Sendable>: Sendable {
  public let value: Value
  public let commit: Int
  /// 读之前本进程数到的提交号：这份读出至少反映到这里（同 `Snapshot.version`）
  public let version: Int
}

/// 一次读出，与接着它观察要的那些。是引用：拿着它的（去处、页、块）只多一个指针。按值带着的话，读出的那一大份摊在每个拿着它的结构里，
/// 编译器给这些结构生成的拷贝函数按「可空」的层数成倍地长，正式配置编不完。
public final class Snapshot<Value: Sendable>: Sendable {
  /// 不是从库里读出的一份：接着它观察时从头读一遍。
  public convenience init(unread value: Value) {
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
