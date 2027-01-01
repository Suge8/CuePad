import Foundation
import OSLog

public actor CueStore {
  let db: SQLite
  nonisolated let queue: DispatchSerialQueue?
  private nonisolated let executor: UnownedSerialExecutor
  public nonisolated var unownedExecutor: UnownedSerialExecutor { executor }
  nonisolated let reader: CueStore?
  nonisolated let rereader: CueStore?
  /// 同一个库的读写各实例共用一份
  nonisolated let subscriptions: Subscriptions
  public nonisolated let files: AttachmentFiles
  public nonisolated let libraryDirectory: URL
  public nonisolated let databasePath: String
  public nonisolated let timing: Timing
  /// 这台 Mac 开没开手机遥控：同一个库的读写各实例共用一份（`RemoteControl`）。
  public nonisolated let remote: RemoteControl
  package nonisolated let hearing: Hearing
  /// 这个库所在的 Mac（手机为 nil）：`hostID` 是它的会话，由这里补任务、收空任务、请休眠、对齐标题，别的设备只改卡与发话。
  /// 同一台 Mac 上的命令行由环境变量 `hostEnvironmentKey` 给（Cue 的工具进程由 App 给）；没给的写完由 App 收到改动后再判（`settleHostedSessions`）。
  public nonisolated let host: String?
  public static let hostEnvironmentKey = "CUEPAD_HOST"
  var readsLastHeard = false
  private var syncSubscribers: [UUID: AsyncStream<SyncChange>.Continuation] = [:]
  private(set) var syncGeneration = 0
  private(set) var syncDeltas: [(generation: Int, delta: PendingSync?)] = []
  private static let syncDeltaLimit = 256
  private let notificationNames: [Table: String]
  private let changeListener: ChangeListener?
  private var seenVersions: [Table: Int64]
  /// 上一次数提交时，别的进程写到了哪（`SQLite.landed`）
  private var others: Int64?

  public init(location: LibraryLocation, timing: Timing = .system, host: String? = nil) throws {
    for table in Table.allCases { table.record?.checkDeclaration() }
    let url = location.databaseURL
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let connection = try SQLite(path: url.path)
    try connection.exec("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL")
    if try Self.userVersion(connection) != Schema.version { try Self.migrate(connection) }
    try connection.exec(Self.shadowedEmptyTasks)
    try connection.exec(Self.guards)
    try connection.exec(Self.taskSessionEvents)
    try connection.exec(Self.conflictCopyChecks)
    try connection.trackChangedColumns()
    let queue = DispatchSerialQueue(label: "CueStore", qos: .userInitiated)
    let names = ChangeNotification.names(forDatabase: url)
    let listener = ChangeListener(names: names)
    self.queue = queue
    executor = queue.asUnownedSerialExecutor()
    let remote = RemoteControl(), hearing = Hearing(), subscriptions = Subscriptions()
    self.remote = remote
    self.hearing = hearing
    self.subscriptions = subscriptions
    reader = try CueStore(reading: location, timing: timing, remote: remote, hearing: hearing, subscriptions: subscriptions, on: nil)
    rereader = try CueStore(
      reading: location, timing: timing, remote: remote, hearing: hearing, subscriptions: subscriptions,
      on: DispatchSerialQueue(label: "CueStore.rereads", qos: .userInitiated))
    db = connection
    self.timing = timing
    self.host = host
    files = Self.files(of: location)
    libraryDirectory = location.directory
    databasePath = location.databaseURL.path
    notificationNames = names
    changeListener = listener
    let dataVersion = try connection.first("PRAGMA data_version") { $0.int(0) } ?? 0
    seenVersions = Dictionary(uniqueKeysWithValues: Table.allCases.map { ($0, dataVersion) })
    others = dataVersion
    Task { [weak self, events = listener.events] in
      for await _ in events { await self?.externalChangeNotified() }
    }
  }

  private static func userVersion(_ connection: SQLite) throws -> Int {
    try connection.first("PRAGMA user_version") { Int($0.int(0)) } ?? 0
  }

  private static func migrate(_ connection: SQLite) throws {
    _ = try connection.transaction {
      let version = try userVersion(connection)
      if version == Schema.version { return }
      if version == 0 {
        try connection.exec(Schema.create)
      } else {
        if version < Schema.baseVersion { throw CueStoreError.schemaTooOld(version) }
        if version > Schema.version { throw CueStoreError.unsupportedSchemaVersion(version) }
        for step in Schema.upgrades[(version - Schema.baseVersion)...] { try connection.exec(step) }
      }
      try connection.exec("PRAGMA user_version = \(Schema.version)")
    }
  }

  private init(
    reading location: LibraryLocation, timing: Timing, remote: RemoteControl, hearing: Hearing, subscriptions: Subscriptions, on queue: DispatchSerialQueue?
  ) throws {
    let connection = try SQLite(path: location.databaseURL.path)
    try connection.exec(Self.shadowedEmptyTasks)
    try connection.exec("PRAGMA query_only = ON")
    self.queue = queue
    executor = queue?.asUnownedSerialExecutor() ?? MainActor.sharedUnownedExecutor
    reader = nil
    rereader = nil
    self.remote = remote
    self.hearing = hearing
    self.subscriptions = subscriptions
    host = nil
    db = connection
    self.timing = timing
    files = Self.files(of: location)
    libraryDirectory = location.directory
    databasePath = location.databaseURL.path
    notificationNames = [:]
    changeListener = nil
    seenVersions = [:]
  }

  static func files(of location: LibraryLocation) -> AttachmentFiles {
    AttachmentFiles(library: location.directory, caches: location.caches)
  }

  public static var supportedSchemaVersions: ClosedRange<Int> { Schema.baseVersion...Schema.version }
  public static var peerFloor: Int { Schema.peerFloor }

  public static func schemaVersion(of url: URL) -> Int? {
    guard FileManager.default.fileExists(atPath: url.path), let connection = try? SQLite(path: url.path) else { return nil }
    return (try? connection.first("PRAGMA user_version") { Int($0.int(0)) }) ?? nil
  }

  private func externalChangeNotified() {
    guard let posted = changeListener?.drain(), !posted.isEmpty else { return }
    let version = try? db.first("PRAGMA data_version") { $0.int(0) }
    let changed = posted.filter { version == nil || seenVersions[$0] != version }
    for table in posted { seenVersions[table] = version }
    guard !changed.isEmpty else { return }
    if host != nil, !changed.isDisjoint(with: [.cards, .projects, .deliveryRequests]) {
      Self.logged("本机别的进程改了库之后没判成会话要不要休眠") { try write { try settleHostedSessions() } }
    }
    committed(changed, nil)
    if !changed.isDisjoint(with: Table.synced) {
      syncChanged(nil, in: changed, urgent: changed.contains { if case .gathered = Table.live[$0] { false } else { Table.live[$0] != nil } })
    }
  }

  /// 数一次提交，叫醒读过它改的那些的。`changes` 为 nil：只知道动了哪几张表。
  func committed(_ tables: Set<Table>, _ changes: Changes?) {
    let (revision, others) = db.landed()
    let (commit, subscribers) = subscriptions.committed(tables, others == self.others ? changes : nil, at: revision)
    self.others = others
    let woken = subscribers.filter { subscriber in
      changes.map { touches(tables, $0, reading: subscriber.reads, scopes: subscriber.scopes) } ?? true
    }
    subscriptions.wake(woken.map(\.token), at: commit)
  }

  /// 库里"现在几点"只从这里取：本机的钟，取整到库里存的毫秒。
  nonisolated var stamp: Date { Date(timeIntervalSince1970: (timing.now().timeIntervalSince1970 * 1000).rounded() / 1000) }

  func write<T>(_ body: () throws -> T) throws -> T {
    let (result, changes) = try db.transaction {
      let value = try body()
      try collectSettledConflictCopies()
      try reconcileTaskSessionEvents()
      return value
    }
    let tables = Set(changes.tables.compactMap(Table.init(rawValue:)))
    committed(tables, changes)
    for table in tables { ChangeNotification.post(notificationNames[table]!) }
    if !tables.isDisjoint(with: Table.synced) || tables.contains(.syncRecords) {
      let delta = Self.logged("算不出待推送增量") { try pendingSync(in: changes) }
      let deleted = !changes.deletedFrom.isDisjoint(with: Table.synced.map(\.rawValue))
      if delta.map({ !$0.saves.isEmpty || !$0.deletes.isEmpty || deleted }) ?? true {
        syncChanged(delta, in: tables, urgent: delta.flatMap { delta in Self.logged("算不出要不要马上传") { try urgent(among: delta) } } ?? true)
      }
    }
    return result
  }

  private static let syncLog = Logger(subsystem: AppIdentity.id, category: "sync")

  private static func logged<T>(_ what: String, _ body: () throws -> T) -> T? {
    do { return try body() } catch {
      syncLog.error("\(what, privacy: .public)：\(String(describing: error), privacy: .public)")
      return nil
    }
  }

  func syncChanged(_ delta: PendingSync?, in tables: Set<Table>, urgent: Bool) {
    syncGeneration += 1
    syncDeltas.append((syncGeneration, delta))
    if syncDeltas.count > Self.syncDeltaLimit { syncDeltas.removeFirst() }
    for subscriber in syncSubscribers.values { subscriber.yield(SyncChange(tables: tables, urgent: urgent)) }
  }

  package func syncChanges() -> AsyncStream<SyncChange> {
    let (stream, continuation) = AsyncStream<SyncChange>.makeStream()
    let token = UUID()
    syncSubscribers[token] = continuation
    continuation.onTermination = { _ in Task { await self.removeSyncSubscriber(token) } }
    return stream
  }

  private func removeSyncSubscriber(_ token: UUID) { syncSubscribers[token] = nil }

  func select<R: Record>(
    _ type: R.Type, where condition: String = "1", _ arguments: [any SQLBindable] = [],
    orderBy: String = "rowid", limit: Int = -1, offset: Int = 0
  ) throws -> [R] {
    let sql = """
      SELECT \(R.selection) FROM \(R.table.rawValue)
      WHERE \(condition) ORDER BY \(orderBy) LIMIT ? OFFSET ?
      """
    let rows = try db.query(sql, arguments + [limit, offset]) { R(row: $0) }
    return R.self is any AwaitsServer.Type ? try knowingReach(rows) : rows
  }

  /// 同 `select`，先定是哪几行、再按行取：行多、一次只变一两行的用它，重读时别的行不必再解（`SQLite.rows`）。
  func gather<R: Record>(
    _ type: R.Type, where condition: String, _ arguments: [any SQLBindable], orderBy: String, limit: Int = -1, offset: Int = 0, selection: String = R.selection
  ) throws -> [R] {
    let rows = try db.query(
      "SELECT rowid FROM \(R.table.rawValue) WHERE \(condition) ORDER BY \(orderBy) LIMIT ? OFFSET ?", arguments + [limit, offset]) { $0.int(0) }
    return try db.rows(rows, of: R.table, selecting: selection) { R(row: $0) }
  }

  /// 最近写进这张表的那条。认编号不认行号：最后一行删掉后，下一条会用回它的行号。
  func newest(_ table: Table) throws -> String? { try db.first("SELECT id FROM \(table.rawValue) ORDER BY rowid DESC LIMIT 1") { $0.text(0) } }

  func find<R: Record>(_ type: R.Type, _ id: any SQLBindable) throws -> R? {
    try select(type, where: "id = ?", [id]).first
  }

  @discardableResult
  func insert<R: Record>(_ record: R, ignoringExisting: Bool = false) throws -> Bool {
    let placeholders = R.columns.names.map { _ in "?" }.joined(separator: ", ")
    try db.run(
      """
      INSERT INTO \(R.table.rawValue) (\(R.columns.names.joined(separator: ", "))) VALUES (\(placeholders))
      \(ignoringExisting ? "ON CONFLICT(id) DO NOTHING" : "")
      """, record.bindings)
    return db.changes > 0
  }

  func upsert<R: Record>(_ record: R, updating: [String]? = nil) throws {
    try db.run(Self.upsertSQL(R.table, R.columns.names, updating: updating), record.bindings)
  }

  static func upsertSQL(_ table: Table, _ columns: [String], updating: [String]? = nil) -> String {
    """
    INSERT INTO \(table.rawValue) (\(columns.joined(separator: ", "))) VALUES (\(columns.map { _ in "?" }.joined(separator: ", ")))
    ON CONFLICT(id) DO UPDATE SET \((updating ?? Array(columns.dropFirst())).map { "\($0) = excluded.\($0)" }.joined(separator: ", "))
    """
  }

  func update<R: Record>(_ record: R) throws {
    let assignments = R.columns.names.dropFirst().map { "\($0) = ?" }.joined(separator: ", ")
    let values = record.bindings
    try db.run("UPDATE \(R.table.rawValue) SET \(assignments) WHERE id = ?", Array(values.dropFirst()) + [values[0]])
  }
}
