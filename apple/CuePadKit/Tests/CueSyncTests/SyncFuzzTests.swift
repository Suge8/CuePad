import CloudKit
import CueStore
import Foundation
import Synchronization
import Testing

@testable import CueSync

/// 三台设备连同一朵模拟云，按种子乱序地写、发、收，云按同一种子注入故障；最后都联网、同步到静止，各端应一致、不丢、不重、不卡。
/// 重放或加量（xcodebuild 只把 TEST_RUNNER_ 前缀的变量带进测试进程）：
/// `TEST_RUNNER_CUEPAD_SYNC_FUZZ_SEEDS=1234`（一个）或 `=1-300`（一段），`TEST_RUNNER_CUEPAD_SYNC_FUZZ_STEPS=2000`。
@Suite struct SyncFuzzTests {
  static let environment = ProcessInfo.processInfo.environment
  static let seeds: [UInt64] = {
    let given = environment["CUEPAD_SYNC_FUZZ_SEEDS"] ?? "1-12"
    let bounds = given.split(separator: "-").compactMap { UInt64($0) }
    return bounds.count == 2 ? Array(bounds[0]...bounds[1]) : bounds
  }()
  static let steps = environment["CUEPAD_SYNC_FUZZ_STEPS"].flatMap { Int($0) } ?? 600

  @Test(arguments: seeds) func devicesConvergeUnderFaults(seed: UInt64) async throws {
    let run = try FuzzRun(seed: seed)
    let failures = try await run.play(steps: Self.steps)
    for failure in failures { Issue.record("种子 \(seed)（\(Self.steps) 步）：\(failure)") }
  }
}

private final class Dice: Sendable {
  private struct State {
    var rng: UInt64
    var device = 0
    var offline: Set<Int> = []
    var calm = false
  }
  private let state: Mutex<State>

  init(_ seed: UInt64) { state = Mutex(State(rng: seed)) }

  func roll(_ n: Int) -> Int {
    state.withLock { state in
      state.rng &+= 0x9E37_79B9_7F4A_7C15
      var z = state.rng
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return Int((z ^ (z >> 31)) % UInt64(n))
    }
  }

  func chance(_ percent: Int) -> Bool { roll(100) < percent }
  func pick<T>(_ items: [T]) -> T? { items.isEmpty ? nil : items[roll(items.count)] }

  func acting(_ device: Int) { state.withLock { $0.device = device } }
  func toggleOffline(_ device: Int) { state.withLock { if $0.offline.remove(device) == nil { $0.offline.insert(device) } } }
  func calmDown() { state.withLock { $0.calm = true; $0.offline = [] } }

  func fault(_ request: SimulatedCloud.Request) -> SimulatedCloud.Fault? {
    let (calm, offline) = state.withLock { ($0.calm, $0.offline.contains($0.device)) }
    if calm { return nil }
    if offline { return .offline }
    switch request {
    case .upload(let ids):
      if chance(5) { return .offline }
      if chance(6) { return .replyLost }
      if chance(10) { return .failing(Set(ids.filter { _ in chance(50) })) }
    case .changes:
      if chance(8) { return .offline }
      if chance(8) { return .replay(1 + roll(6)) }
      if chance(2) { return .tokenExpired }
    }
    return nil
  }
}

private struct Device {
  let name: String
  let rig: Rig
  let puller: ZonePuller
  var flights: [Flight] = []
  var store: CueStore { rig.store }
  var coordinator: SyncCoordinator { rig.coordinator }
}

/// 一批上传的三步拆开走（挑批、到云、回复），中间能插进别的写、拉与上传，同 `RecordSender` 里并发的那几路。
private struct Flight {
  enum Stage { case picked, reserved, landed(SentRecords) }
  var batch: OutgoingBatch
  var stage = Stage.picked
}

private enum Write {
  case saved(Int64)
  case deleted
}

private let watched: [Table] = [.projects, .cards, .cueMessages, .piMessages]

private final class FuzzRun {
  let dice: Dice
  let cloud = SimulatedCloud()
  var devices: [Device]
  /// 各端对每条记录的最后一次写（含写引出的连带改动）。
  var lastWrites: [SyncKey: [Int: Write]] = [:]
  var deletedEver: Set<SyncKey> = []
  /// 每段卡片正文（各次写的字都不同）写在哪张卡上、写的那台当时已见过这张卡的哪些正文。
  var bodies: [String: (card: String, seen: Set<String>)] = [:]
  /// 各台见过的每张卡的正文，连同这些正文的写者当时见过的：被这样的正文盖掉是先后，不是冲突。
  var seen: [Int: [String: Set<String>]] = [:]
  /// 哪台出现过的冲突副本：副本 id → 原卡与正文。
  var copies: [String: (original: String, body: String)] = [:]
  var copiesOn: [Int: Set<String>] = [:]
  var lastStamp: Int64 = 0
  var counter = 0
  var log: [String] = []
  var acting = 0

  init(seed: UInt64) throws {
    dice = Dice(seed)
    let cloud = cloud
    devices = []
    devices = try ["mac", "phone", "ipad"].map { name in
      let rig = try Rig()
      return Device(name: name, rig: rig, puller: ZonePuller(source: Tap(cloud: cloud, run: self), coordinator: rig.coordinator))
    }
  }

  func play(steps: Int) async throws -> [String] {
    let dice = dice
    await cloud.inject(pageSize: 1 + dice.roll(6)) { dice.fault($0) }
    for _ in 0..<steps {
      let d = dice.roll(devices.count)
      dice.acting(d)
      acting = d
      switch dice.roll(100) {
      case 0..<45: try await write(d)
      case 45..<60: try await pick(d)
      case 60..<78: try await advance(d)
      case 78..<95: await pull(d)
      default:
        dice.toggleOffline(d)
        note(d, "切换联网")
      }
      try observe(d)
    }
    dice.calmDown()
    log.append("—— 收尾 ——")
    return try await settle()
  }

  // MARK: 写

  private func write(_ d: Int) async throws {
    let store = devices[d].store
    counter += 1
    let text = "\(devices[d].name)-\(counter)"
    let before = try await snapshot(d)
    try await nextMillisecond()
    let cards = try RawDB(devices[d].rig.fixture.url).rows("SELECT id FROM cards ORDER BY createdAt, body").map { UUID(uuidString: $0[0])! }
    switch dice.roll(d == 0 ? 8 : 6) {
    case 0, 1:
      let card = try await store.createCard(body: text)
      bodies[text] = (card.id.uuidString.lowercased(), [])
      note(d, "新卡 \(card.id.short) \(text)")
    case 2:
      guard let id = dice.pick(cards) else { return }
      try await store.updateCard(id) { $0.body = text }
      bodies[text] = (id.uuidString.lowercased(), seen[d]?[id.uuidString.lowercased()] ?? [])
      note(d, "改卡 \(id.short) → \(text)")
    case 3:
      guard let id = dice.pick(cards) else { return }
      if dice.chance(50) {
        _ = try await store.trashCard(id)
        note(d, "扔卡 \(id.short)")
      } else {
        try await store.purgeCard(id)
        note(d, "删卡 \(id.short)")
      }
    case 4:
      try await store.updateProject(Project.defaultID) { $0.name = text }
      note(d, "改项目名 \(text)")
    case 5:
      _ = try await store.addCueMessage(.you, text: text)
      note(d, "对 Cue 说 \(text)")
    case 6:
      let ids = try await store.cueMessagesToDeliver().map(\.id)
      try await store.markCueMessagesDelivered(ids)
      note(d, "送达 \(ids.count) 句")
    default:
      let message = ChatMessage(sessionID: "s1", entryID: "e\(counter)", seq: Int64(counter), role: .pi, text: text, at: .now)
      try await store.writeTranscript(SessionTranscript(sessionID: "s1", messages: [message], recap: Recap()))
      note(d, "会话消息 \(text)")
    }
    let after = try await snapshot(d)
    for (key, stamp) in after where before[key] != stamp { lastWrites[key, default: [:]][d] = .saved(stamp) }
    for key in before.keys where after[key] == nil {
      lastWrites[key, default: [:]][d] = .deleted
      deletedEver.insert(key)
    }
    lastStamp = max(lastStamp, after.values.max() ?? 0)
  }

  /// 每次写落在不同的毫秒、且晚于拉取合并时给的"较新者 + 1"：同一毫秒的两次写在 `modifiedAt` 上分不出先后，真机上一次往返远长于 1 毫秒。
  private func nextMillisecond() async throws {
    while Int64((Date.now.timeIntervalSince1970 * 1000).rounded()) <= lastStamp + 1 { try await Task.sleep(for: .microseconds(200)) }
  }

  /// 副本在哪台没了（拉到别处的删除）也算删过。
  private func observe(_ d: Int) throws {
    var present: Set<String> = []
    for row in try RawDB(devices[d].rig.fixture.url).rows("SELECT id, body, ifnull(conflictOf, '') FROM cards") {
      let (id, body, original) = (row[0], row[1], row[2])
      seen[d, default: [:]][id, default: []].formUnion([body] + (bodies[body]?.seen ?? []))
      guard !original.isEmpty else { continue }
      present.insert(id)
      if copies[id] == nil { copies[id] = (original, body) }
    }
    for id in copiesOn[d, default: []].subtracting(present) { deletedEver.insert(SyncKey(table: .cards, id: id)) }
    copiesOn[d] = present
  }

  private func snapshot(_ d: Int) async throws -> [SyncKey: Int64] {
    var rows: [SyncKey: Int64] = [:]
    for table in watched {
      for (id, stamp) in try await devices[d].store.modifiedAts(in: table) { rows[SyncKey(table: table, id: id)] = stamp }
    }
    return rows
  }

  // MARK: 发

  private func pick(_ d: Int) async throws {
    let lane = dice.chance(50) ? Lane.live : .bulk
    let busy = Set(devices[d].flights.flatMap(\.batch.names))
    guard let batch = try? await devices[d].coordinator.nextBatch(
      lane, limit: 1 + dice.roll(6), urgentOnly: lane == .live && dice.chance(30), excluding: busy), !batch.isEmpty
    else { return }
    devices[d].flights.append(Flight(batch: batch))
    note(d, "挑批 \(batch.names.map { $0.prefix(8) }.sorted())")
  }

  private func advance(_ d: Int) async throws {
    guard !devices[d].flights.isEmpty else { return }
    let index = dice.roll(devices[d].flights.count)
    if try await step(d, index) { devices[d].flights.remove(at: index) }
  }

  /// 走一步，这一批走完了回 true。
  private func step(_ d: Int, _ index: Int) async throws -> Bool {
    var flight = devices[d].flights[index]
    defer { devices[d].flights[index] = flight }
    switch flight.stage {
    case .picked:
      flight.batch = try await devices[d].coordinator.reserveForUpload(flight.batch).batch
      flight.stage = .reserved
      return flight.batch.isEmpty
    case .reserved:
      let sent = await cloud.upload(saving: flight.batch.saves, deleting: flight.batch.deletes)
      flight.stage = .landed(sent)
      let saved = sent.saved.map { "\($0.recordID.recordName.prefix(8))@\($0.modifiedAt ?? 0)" } + sent.deleted.map { "删 \($0.recordName.prefix(8))" }
      let failed = sent.failedSaves.map { "\($0.record.recordID.recordName.prefix(8)) \($0.error.code.rawValue)" } + sent.failedDeletes.map { "删 \($0.id.recordName.prefix(8)) \($0.error.code.rawValue)" }
      note(d, "到云 收下 \(saved)、失败 \(failed)")
      return false
    case .landed(let sent):
      _ = await devices[d].coordinator.sent(sent, for: flight.batch)
      note(d, "回复 \(flight.batch.names.map { $0.prefix(8) }.sorted())")
      return true
    }
  }

  // MARK: 收

  private func pull(_ d: Int) async {
    let result = try? await devices[d].puller.pull()
    note(d, "拉取 \(result.map { "\($0)" } ?? "失败")")
  }

  // MARK: 静止与检查

  private func settle() async throws -> [String] {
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
          let sync = try [0, d].map { try RawDB(devices[$0].rig.fixture.url).rows("SELECT pushedModifiedAt, sentModifiedAt FROM syncRecords WHERE recordName = '\(id)'").first ?? [] }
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
    // 冲突副本与原卡正文相同不算重：副本留的是当时落败的那段，之后同一段又在原卡上胜出时副本不回收，这是冲突规则现有的行为。
    for (table, column, row, key) in [
      (Table.cards, "body", "substr(id, 1, 8) || '←' || ifnull(substr(conflictOf, 1, 8), '')", "ifnull(conflictOf, '')"),
      (.cueMessages, "text", "substr(id, 1, 8)", "''"), (.piMessages, "text", "substr(id, 1, 8)", "''"),
    ] {
      let rows = try RawDB(devices[0].rig.fixture.url).rows(
        "SELECT \(column), group_concat(\(row), ' ') FROM \(table.rawValue) GROUP BY \(column), \(key) HAVING COUNT(*) > 1")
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
    let cloudNames = Set(await cloud.records(final.values.flatMap { rows in rows.keys.map { CKRecord.ID(recordName: $0, zoneID: testZone) } }).map(\.recordID.recordName))
    let localNames = Set(final.values.flatMap(\.keys))
    if cloudNames != localNames { failures.append("云上缺：\(localNames.subtracting(cloudNames).map { $0.prefix(8) })") }
    return failures.isEmpty ? [] : failures + history(failures)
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
private struct Tap: ZoneChangeSource, @unchecked Sendable {
  let cloud: SimulatedCloud
  unowned let run: FuzzRun

  func changes(since token: Data?, keys: [String]) async throws -> ZoneChangeBatch {
    let d = run.acting
    do {
      let batch = try await cloud.changes(since: token, keys: keys)
      run.note(d, "拉到 \(batch.modifications.map { "\($0.recordID.recordName.prefix(8))@\(($0["modifiedAt"] as? NSNumber)?.int64Value ?? 0)" }) 删 \(batch.deletions.map { $0.id.recordName.prefix(8) })\(batch.moreComing ? " 还有" : "")")
      return batch
    } catch {
      run.note(d, "拉取断开 \((error as? CKError)?.code.rawValue ?? 0)")
      throw error
    }
  }

  func records(_ ids: [CKRecord.ID]) async throws -> [CKRecord] {
    let found = await cloud.records(ids)
    run.note(run.acting, "补拉 \(found.map { $0.recordID.recordName.prefix(8) })")
    return found
  }
}

extension UUID {
  fileprivate var short: String { uuidString.prefix(8).lowercased() }
}
