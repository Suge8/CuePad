import CloudKit
import CueStore
import Foundation

extension SyncCoordinator {
  /// 升级后补列补到哪了（`ZonePuller.fillPage`），每落一页存一次：App 被切走、划掉、断网后再来接着下一页。
  struct TableFill: Codable {
    let table: Table
    /// 开始时这张表的列。补到一半又升级、它的列又多了，之前取的没带新的：对不上就这张表从头再来。
    let columns: [String]
    /// 其中旧版不认得的。
    let missing: [String]
    /// 下一页从哪起：按名字取的是上一页最后一个记录名，按类型查的是服务器给的游标。
    var after: Data?

    /// 整张表是这一版才有的。
    var isNew: Bool { Set(missing) == Set(columns).subtracting(["id"]) }
  }

  /// 这一版同步、而本机的记录拉到时还不认得的列，按表：新版加的列与表，旧版拉取时不要、不认，令牌照样往前走。
  /// 有就把这几张表补一遍（`fillInProgress`）；一张表补完之前上传不替这些列发空值（`record(for:unpulled:)`），
  /// 落库时本机为空的取服务器上的（`CueStore.applyRemote` 的 `filling`）：否则升级后一改，整条上传就把别台写的这几列清空。
  func unpulledColumns() async throws -> [Table: Set<String>] {
    guard let pulled = try await pulledFields() else { return [:] }
    var unpulled: [Table: Set<String>] = [:]
    for table in Table.synced {
      let missing = Set(table.columns.filter { $0 != "id" && !pulled.contains(Self.field($0, of: table)) })
      if !missing.isEmpty { unpulled[table] = missing }
    }
    return unpulled
  }

  /// 本机的记录是照哪些列拉的（`pulledFieldsKey`）。从没拉过的是 nil：不缺什么。拉过而没记的是会记这份之前的版本拉的，不知道当时认得哪些，全当没拉到。
  private func pulledFields() async throws -> Set<String>? {
    if let stored = try await store.syncState(Self.pulledFieldsKey) {
      return Set(String(decoding: stored, as: UTF8.self).split(separator: "\n").map(String.init))
    }
    return try await store.syncState(ZonePuller.tokenKey) == nil ? nil : []
  }

  /// 在补哪张表、下一页从哪起；都补完了是 nil。
  func fillInProgress() async throws -> TableFill? {
    let unpulled = try await unpulledColumns()
    guard let table = Table.synced.first(where: { unpulled[$0] != nil }), let missing = unpulled[table] else { return nil }
    if let stored = try await store.syncState(Self.fillKey), let fill = try? JSONDecoder().decode(TableFill.self, from: stored),
      fill.table == table, fill.columns == table.columns {
      return fill
    }
    return TableFill(table: table, columns: table.columns, missing: missing.sorted())
  }

  /// 只带缺的那几列取回的一页：本机记着的就是服务器上这一版的，补进去；交回别的，那几条别处又改过（或本机还不知道服务器上的是哪一版），得取整条。
  func fill(_ records: [CKRecord]) async throws -> [CKRecord.ID] {
    guard canSync else { throw SyncPaused() }
    var changes: [RemoteChange] = [], others: [CKRecord.ID] = []
    for record in records {
      if try await knows(record), let row = RecordMapper.row(from: record) { changes.append(.fill(row)) } else { others.append(record.recordID) }
    }
    try await land(changes)
    return others
  }

  /// 一页落了库：还有下一页就记下从哪起，没有了这张表的列就都拉过了。
  func filled(_ fill: TableFill, next: Data?) async throws {
    if let next {
      var fill = fill
      fill.after = next
      return try await store.setSyncState(Self.fillKey, try JSONEncoder().encode(fill))
    }
    let pulled = try await pulledFields() ?? []
    try await store.setSyncState([
      Self.pulledFieldsKey: Self.encode(pulled.union(fill.columns.map { Self.field($0, of: fill.table) }).sorted()), Self.fillKey: nil,
    ])
  }

  func restartFill() async throws { try await store.setSyncState(Self.fillKey, nil) }
}
