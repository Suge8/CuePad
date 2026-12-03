import CloudKit
import CueStore
import Foundation

@testable import CueSync

extension FuzzRun {
  func settle() async throws -> [String] {
    for d in devices.indices {
      while !devices[d].flights.isEmpty {
        if try await step(d, 0) { devices[d].flights.removeFirst() }
      }
    }
    var rounds = 0
    var quiet = false
    while !quiet {
      rounds += 1
      guard rounds <= 20 else { return ["20 轮还没静止"] + tail }
      quiet = true
      for d in devices.indices {
        for lane in Lane.allCases {
          for _ in 0..<50 {
            let batch = try await devices[d].coordinator.nextBatch(lane, limit: CloudKitLimits.recordsPerRequest)
            guard !batch.isEmpty else { break }
            quiet = false
            note(d, "收尾挑批 \(batch.names.map { $0.prefix(8) }.sorted())")
            devices[d].flights = [Flight(batch: batch)]
            while try await !step(d, 0) {}
            devices[d].flights = []
          }
        }
      }
      for d in devices.indices {
        acting = d
        defer { try? observe(d) }
        if try await devices[d].puller.pull() == .newData { quiet = false }
      }
    }
    return try await check()
  }

  private func check() async throws -> [String] {
    var failures: [String] = []
    var tables: [[Table: [String: [String]]]] = []
    for device in devices {
      let pending = try await device.store.pendingSync()
      if !pending.saves.isEmpty || !pending.deletes.isEmpty {
        failures.append("\(device.name) 静止后还有待发送：\(pending.saves.map { "\($0.table) \($0.id.prefix(8))" } + pending.deletes.map { "删 \($0.prefix(8))" })")
      }
      let issues = await device.coordinator.issues
      if !issues.isEmpty { failures.append("\(device.name) 有同步问题：\(issues)") }
      tables.append(try dump(device))
    }
    for table in Table.synced {
      let rows = tables.map { $0[table] ?? [:] }
      for d in 1..<rows.count where rows[d] != rows[0] {
        let ids = Set(rows[0].keys).union(rows[d].keys).filter { rows[0][$0] != rows[d][$0] }.sorted()
        for id in ids.prefix(5) {
          let (mine, theirs) = (rows[0][id] ?? ["无"], rows[d][id] ?? ["无"])
          let sync = try [0, d].map { try RawDB(devices[$0].rig.fixture.url).rows("SELECT pushedModifiedAt, sentDigests FROM syncRecords WHERE recordName = '\(id)'").first ?? [] }
          failures.append(
            "\(table) \(id.prefix(8)) 不一致：\(devices[0].name) \(mine.filter { !theirs.contains($0) }) 已推送/已发 \(sync[0]) / \(devices[d].name) \(theirs.filter { !mine.contains($0) }) 已推送/已发 \(sync[1])")
        }
      }
    }
    let final = tables[0]
    for (key, writes) in lastWrites.sorted(by: { $0.key.id < $1.key.id }) {
      let kept = final[key.table]?[key.id].flatMap(Self.modifiedAt)
      let saves = writes.values.compactMap { if case .saved(let stamp) = $0 { stamp } else { nil } }
      if deletedEver.contains(key) {
        // 删与别处没见过这次删的改并发时，谁后到服务器谁留下（拉到删就删；改先撞上已删的记录就当新建再传）：没了，或留下的是哪台的最后一写，都算按规则。
        // 冲突副本是拉取时生成的，不在 `lastWrites` 里：各台生成的同一份副本 id 相同，一台删了、另一台的又传上来，同样按这条规则。
        if let kept, !saves.contains(kept), final[key.table]?[key.id]?.contains("conflictOf=NULL") != false { failures.append("删过的 \(key.table) \(key.id.prefix(8)) 留下的 @\(kept) 不是哪台的最后一写") }
        continue
      }
      for (d, write) in writes.sorted(by: { $0.key < $1.key }) {
        guard case .saved(let mine) = write else { continue }
        if let kept, kept >= mine { continue }
        failures.append("丢了写：\(devices[d].name) 写的 \(key.table) \(key.id.prefix(8))@\(mine)，最后留下的是 \(kept.map { "@\($0)" } ?? "没有")")
      }
    }
    // 每次写的字都不同：两行同字，只能是冲突副本留着与原卡一样的那段（副本被改过就换了字）。
    for (table, column, row) in [
      (Table.cards, "body", "substr(id, 1, 8) || '←' || ifnull(substr(conflictOf, 1, 8), '')"),
      (.cueMessages, "text", "substr(id, 1, 8)"), (.piMessages, "text", "substr(id, 1, 8)"),
    ] {
      let rows = try RawDB(devices[0].rig.fixture.url).rows(
        "SELECT \(column), group_concat(\(row), ' ') FROM \(table.rawValue) GROUP BY \(column) HAVING COUNT(*) > 1")
      for row in rows { failures.append("重复：\(table) 里 \(row[0]) 有这几行 \(row[1])") }
    }
    let cards = Dictionary(uniqueKeysWithValues: try RawDB(devices[0].rig.fixture.url).rows("SELECT id, body FROM cards").map { ($0[0], $0[1]) })
    for (body, origin) in bodies.sorted(by: { $0.key < $1.key }) {
      // 删与改并发时谁后到谁留下，不留副本（见上面删过的那条）。
      guard let kept = cards[origin.card], !deletedEver.contains(SyncKey(table: .cards, id: origin.card)) else { continue }
      let preserved = [kept] + copies.values.filter { $0.original == origin.card }.map(\.body)
      if preserved.contains(where: { $0 == body || bodies[$0]?.seen.contains(body) == true }) { continue }
      failures.append("丢了改：cards \(origin.card.prefix(8)) 的「\(body)」被不知道它的「\(kept)」盖掉，也没留冲突副本")
    }
    // 冲突副本只该出自两台各写了一版：只有一台写过的卡出现副本，是它认不出自己发出的某一版、拿自己的旧字当成了别人的改动。
    // 副本自己被改出的副本不算：别的台拉到冲突时各自生成同一份副本，生成那一下不在 `lastWrites` 里。
    for (id, copy) in copies.sorted(by: { $0.key < $1.key }) where copies[copy.original] == nil {
      let writers = Array(lastWrites[SyncKey(table: .cards, id: copy.original)]?.keys ?? [:].keys)
      guard writers.count == 1, let writer = writers.first else { continue }
      failures.append("多出冲突副本：cards \(copy.original.prefix(8)) 只有 \(devices[writer].name) 写过，却留了它自己的旧字「\(copy.body)」的副本 \(id.prefix(8))")
    }
    let cloudNames = Set(await cloud.records(final.values.flatMap { rows in rows.keys.map { CKRecord.ID(recordName: $0, zoneID: testZone) } }).map(\.recordID.recordName))
    let localNames = Set(final.values.flatMap(\.keys))
    if cloudNames != localNames { failures.append("云上缺：\(localNames.subtracting(cloudNames).map { $0.prefix(8) })") }
    return failures.isEmpty ? [] : failures + [log.prefix(devices.count).joined(separator: "，")] + history(failures)
  }

  private func dump(_ device: Device) throws -> [Table: [String: [String]]] {
    var tables: [Table: [String: [String]]] = [:]
    let db = RawDB(device.rig.fixture.url)
    for table in Table.synced {
      let columns = table.columns
      let id = columns.firstIndex(of: "id") ?? 0
      let rows = try db.rows("SELECT \(columns.map { "quote(\($0))" }.joined(separator: ", ")) FROM \(table.rawValue)")
      tables[table] = Dictionary(uniqueKeysWithValues: rows.map { (Self.unquote($0[id]), zip(columns, $0).map { "\($0)=\($1)" }) })
    }
    return tables
  }

  private static func unquote(_ text: String) -> String { text.trimmingCharacters(in: CharacterSet(charactersIn: "'")) }

  private static func modifiedAt(_ row: [String]) -> Int64? {
    row.first { $0.hasPrefix("modifiedAt=") }.flatMap { Int64($0.dropFirst("modifiedAt=".count)) }
  }

  func note(_ d: Int, _ what: String) { log.append("\(log.count) \(devices[d].name) \(what)") }

  /// 失败里点到的记录，各自经过的每一步。
  private func history(_ failures: [String]) -> [String] {
    let ids = Set(failures.flatMap { $0.split(whereSeparator: { !$0.isHexDigit && $0 != "-" }).filter { $0.count == 8 }.map(String.init) })
    return ids.sorted().map { id in "\(id) 的经过：\n" + log.filter { $0.contains(id) }.suffix(40).joined(separator: "\n") }
  }

  private var tail: [String] { ["最后几步：\n" + log.suffix(30).joined(separator: "\n")] }
}

/// 记下每台设备拉到了什么。
struct Tap: ZoneChangeSource, @unchecked Sendable {
  let cloud: SimulatedCloud
  unowned let run: FuzzRun

  func changes(since token: Data?, keys: [String]) async throws -> ZoneChangeBatch {
    let d = run.acting
    try killed()
    do {
      let batch = try await cloud.changes(since: token, keys: keys)
      run.note(d, "拉到 \(batch.modifications.map { "\($0.recordID.recordName.prefix(8))@\(($0["modifiedAt"] as? NSNumber)?.int64Value ?? 0)" }) 删 \(batch.deletions.map { $0.id.recordName.prefix(8) })\(batch.moreComing ? " 还有" : "")")
      return batch
    } catch {
      run.note(d, "拉取断开 \((error as? CKError)?.code.rawValue ?? 0)")
      throw error
    }
  }

  /// 拉取停在这个请求前：拉取器手里的（追赶时记下的版本、还没存的令牌）随进程没了，`FuzzRun.pull` 接着重启这台。
  private func killed() throws {
    guard run.dice.killsRequest() else { return }
    run.note(run.acting, "拉取途中被杀")
    run.killedMidPull = true
    throw CancellationError()
  }

  func records(_ ids: [CKRecord.ID]) async throws -> [CKRecord] {
    try killed()
    let found = await cloud.records(ids)
    run.note(run.acting, "补拉 \(found.map { $0.recordID.recordName.prefix(8) })")
    return found
  }
}

