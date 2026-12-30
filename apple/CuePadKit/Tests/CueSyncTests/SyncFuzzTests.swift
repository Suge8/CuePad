import CloudKit
import CueStore
import Foundation
import Synchronization
import Testing

@testable import CueSync

/// 三台设备连同一朵模拟云，按种子乱序地写、发、收，云按同一种子注入故障，设备随时被杀掉重启；最后都联网、同步到静止，各端应一致、不丢、不重、不卡。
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

final class Dice: Sendable {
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
  /// 写出来的卡与话用这里的 id：记录的先后常按 id 排，随机 id 会让同一种子每次走出不同的批次。
  func uuid() -> UUID {
    var bytes = (0..<16).map { _ in UInt8(roll(256)) }
    bytes[6] = bytes[6] & 0x0F | 0x40
    bytes[8] = bytes[8] & 0x3F | 0x80
    return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7], bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
  }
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
      // 区忙（带 retryAfter）的单条失败是要等，不是拒收：当成拒收，这一版就卡在本机不再发，直到再改。
      if chance(10) {
        let busy = CKError(.zoneBusy, userInfo: [CKErrorRetryAfterKey: 1 + roll(30)])
        return .failing(Dictionary(uniqueKeysWithValues: ids.filter { _ in chance(50) }.map { ($0, chance(30) ? busy : SimulatedCloud.offline) }))
      }
    case .changes:
      if chance(8) { return .offline }
      if chance(8) { return .replay(1 + roll(6)) }
      if chance(2) { return .tokenExpired }
    case .subscriptions: break
    }
    return nil
  }
}

struct Device {
  let name: String
  let rig: Rig
  let puller: ZonePuller
  let tap: Tap
  var flights: [Flight] = []
  /// 停在半路的这次拉取（`FuzzRun.pull`）。
  var pulling: Task<Void, Never>?
  /// 对过门槛时的 `SyncCoordinator.zoneEpoch`（同 `RecordSender.ready`）：启动、用户决定之后与碰到过区不在都重对。
  var preparedEpoch: Int?
  /// 对过门槛时云上那条门槛的创建时刻：区删了再建就换了（`FuzzRun.checkZoneMisses`）。
  var preparedFloor: Date?
  var store: CueStore { rig.store }
  var coordinator: SyncCoordinator { rig.coordinator }
}

/// 一批上传的三步拆开走（挑批、到云、回复），中间能插进别的写、拉与上传，同 `RecordSender` 里并发的那几路。
struct Flight {
  enum Stage {
    case picked, reserved, landed(SentRecords)

    var name: String {
      switch self {
      case .picked: "挑出"
      case .reserved: "待发"
      case .landed: "已到云"
      }
    }
  }
  var batch: OutgoingBatch
  var stage = Stage.picked
}

enum Write {
  case saved(Int64)
  case deleted
}

let watched: [Table] = [.projects, .cards, .cueMessages, .piMessages]

/// 一场检验的钟：每一步走 1 毫秒，写再多走 1 毫秒（同一毫秒的两次写在 `modifiedAt` 上分不出先后），各台在它上面加自己的钟差。不读真实时间，同一种子每次走出一样的时间戳。
final class SimulatedTime: Sendable {
  private let millisecond = Mutex<Int64>(1_800_000_000_000)

  func tick() { millisecond.withLock { $0 += 1 } }
  var now: Date { Date(timeIntervalSince1970: Double(millisecond.withLock { $0 }) / 1000) }
}

final class FuzzRun {
  static let names = ["mac", "phone", "ipad"]
  let dice: Dice
  let time = SimulatedTime()
  let cloud: SimulatedCloud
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
  /// 区被删时各台知道在服务器上的记录，到这台的用户做出决定为止（`FuzzRun+Zone`）；本机自己删的去掉。
  var guarded: [Int: Set<SyncKey>] = [:]
  var losses: [String] = []
  /// 做"上传本机"决定时那台有的记录。
  var rewound: Set<SyncKey> = []
  /// 各台各条记录此刻的时间戳；换成更早的一版记进 `reverts`（卡片闪回旧字、扔掉的又回来）。
  var shown: [Int: [SyncKey: Int64]] = [:]
  var reverts: [(key: SyncKey, note: String)] = []
  var strayMisses: [String] = []
  var counter = 0
  var log: [String] = []

  init(seed: UInt64) throws {
    dice = Dice(seed)
    let time = time
    let cloud = SimulatedCloud(now: { time.now })
    self.cloud = cloud
    devices = []
    // 各台的钟按种子固定地快或慢：0、几十毫秒（与操作交错）、几秒、几分钟（真机上手机与 Mac 常差这么多）；每四个种子有一个三台都不差。
    let skewed = seed % 4 != 0
    devices = try Self.names.map { name -> Rig in
      let scale = skewed ? dice.pick([0, 50, 5_000, 300_000])! : 0
      let skew = TimeInterval(dice.roll(2 * scale + 1) - scale) / 1000
      // 库与同步的等待都等不到头：拉取 3 秒没回就补发一路（`RequestLimits.hedge`）若按真实时间，会在停着的拉取上偶发，同一种子走出不同的过程。
      let rig = try Rig(timing: Timing(now: { time.now.addingTimeInterval(skew) }, sleep: { _ in try await Task.sleep(for: .seconds(86_400 * 365)) }))
      log.append("\(name) 的钟 \(skew >= 0 ? "+" : "")\(skew) 秒")
      return rig
    }.enumerated().map { device($0, rig: $1) }
  }

  func device(_ d: Int, rig: Rig) -> Device {
    let tap = Tap(cloud: cloud, run: self, device: d)
    return Device(name: Self.names[d], rig: rig, puller: ZonePuller(source: tap, coordinator: rig.coordinator), tap: tap)
  }

  /// 进程被杀再启动：协调器、拉取器、库对象与在路上的几批都丢掉，只留磁盘上的库，从它重新起一份。
  /// 上传停在哪一步（挑出这批后、到云后回复前）就丢在哪一步：云已收下的照样在云上；停在半路的拉取同样丢下，取回还没落库的不落。
  func restart(_ d: Int) async throws {
    let old = devices[d]
    await old.puller.stop()
    await old.pulling?.value
    devices[d] = device(d, rig: try Rig(timing: old.store.timing, directory: old.rig.fixture.directory))
    note(d, "被杀重启，丢下在路上的 \(old.flights.map(\.stage.name))\(old.pulling == nil ? "" : "与拉取")")
  }

  func play(steps: Int) async throws -> [String] {
    let dice = dice
    await cloud.inject(pageSize: 1 + dice.roll(6)) { dice.fault($0) }
    for _ in 0..<steps {
      time.tick()
      let d = dice.roll(devices.count)
      dice.acting(d)
      switch dice.roll(100) {
      case 0..<45: try await write(d)
      case 45..<60: try await pick(d)
      case 60..<78: try await advance(d)
      case 78..<93: _ = await pull(d)
      case 93..<96: try await restart(d)
      case 96 where dice.chance(10): try await deleteZone()
      default:
        dice.toggleOffline(d)
        note(d, "切换联网")
      }
      try await decideIfAsked(d)
      try observe(d)
      await checkZoneMisses(d)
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
    time.tick()
    let cards = try RawDB(devices[d].rig.fixture.url).rows("SELECT id FROM cards ORDER BY createdAt, body").map { UUID(uuidString: $0[0])! }
    switch dice.roll(d == 0 ? 9 : 7) {
    case 0, 1:
      let card = try await store.createCard(body: text, id: dice.uuid())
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
      _ = try await store.addCueMessage(.you, text: text, id: dice.uuid())
      note(d, "对 Cue 说 \(text)")
    case 6:
      // 只挑没改过的副本（正文是当初写在原卡上的那段）：改过的副本与原卡同字后再落败，会有两份同字的副本，那不归收回管。
      let conflicts = try RawDB(devices[d].rig.fixture.url).rows(
        "SELECT c.id, c.conflictOf, c.body FROM cards c JOIN cards o ON o.id = c.conflictOf ORDER BY c.body, c.createdAt"
      ).filter { bodies[$0[2]]?.card == $0[1] }
      guard let conflict = dice.pick(conflicts), let copy = UUID(uuidString: conflict[0]), let original = UUID(uuidString: conflict[1]) else { return }
      let body = conflict[2]
      bodies[body] = (conflict[1], (bodies[body]?.seen ?? []).union(seen[d]?[conflict[1]] ?? []))
      if dice.chance(50) {
        try await store.resolveConflict(copy: copy, keep: .copy)
        note(d, "留副本 \(copy.short) → \(original.short)")
      } else {
        try await store.updateCard(original) { $0.body = body }
        note(d, "原卡改成副本的字 \(original.short) ← \(copy.short)")
      }
    case 7:
      let ids = try await store.cueMessagesToDeliver().map(\.id)
      try await store.markCueMessagesDelivered(ids)
      note(d, "送达 \(ids.count) 句")
    default:
      let message = ChatMessage(sessionID: "s1", entryID: "e\(counter)", seq: Int64(counter), role: .pi, text: text, at: store.timing.now())
      try await store.writeTranscript(SessionTranscript(sessionID: "s1", messages: [message], recap: Recap()))
      note(d, "会话消息 \(text)")
    }
    let after = try await snapshot(d)
    for (key, stamp) in after where before[key] != stamp { lastWrites[key, default: [:]][d] = .saved(stamp) }
    for key in before.keys where after[key] == nil {
      lastWrites[key, default: [:]][d] = .deleted
      deletedEver.insert(key)
      guarded[d]?.remove(key)
    }
  }

  /// 副本在哪台没了（收回或拉到删除）也算删过：收回与别处改副本并发时，同删与改并发一样谁后到服务器谁留下。
  func observe(_ d: Int) throws {
    var present: Set<String> = []
    let db = RawDB(devices[d].rig.fixture.url)
    // 在某一版之上的改动时间戳一定更大（写入时间戳不往回走、合并取两边较大的加一），时间戳往回走就是落下了更早的一版。
    for table in watched {
      for row in try db.rows("SELECT id, modifiedAt FROM \(table.rawValue)") {
        let (key, modifiedAt) = (SyncKey(table: table, id: row[0]), Int64(row[1])!)
        if let before = shown[d]?[key], modifiedAt < before {
          reverts.append((key, "\(devices[d].name) 上 \(table) \(row[0].prefix(8)) 从 @\(before) 退回 @\(modifiedAt)（第 \(log.count) 条记录时）"))
        }
        shown[d, default: [:]][key] = modifiedAt
      }
    }
    try checkGuarded(d)
    for row in try db.rows("SELECT id, body, ifnull(conflictOf, '') FROM cards") {
      let (id, body, original) = (row[0], row[1], row[2])
      seen[d, default: [:]][id, default: []].formUnion([body] + (bodies[body]?.seen ?? []))
      guard !original.isEmpty else { continue }
      present.insert(id)
      if copies[id] == nil { copies[id] = (original, body) }
    }
    for id in copiesOn[d, default: []].subtracting(present) { deletedEver.insert(SyncKey(table: .cards, id: id)) }
    copiesOn[d] = present
  }

  func snapshot(_ d: Int) async throws -> [SyncKey: Int64] {
    var rows: [SyncKey: Int64] = [:]
    for table in watched {
      for (id, stamp) in try await devices[d].store.modifiedAts(in: table) { rows[SyncKey(table: table, id: id)] = stamp }
    }
    return rows
  }

  // MARK: 发

  private func pick(_ d: Int) async throws {
    guard await prepare(d) else { return }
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
  func step(_ d: Int, _ index: Int) async throws -> Bool {
    var flight = devices[d].flights[index]
    defer { devices[d].flights[index] = flight }
    switch flight.stage {
    case .picked:
      do { flight.batch = try await devices[d].coordinator.reserveForUpload(flight.batch).batch } catch is SyncPaused {
        // 挑出之后别的请求碰到区不在、停下等决定了：这批不发，同 `RecordSender`
        note(d, "停下，不发 \(flight.batch.names.map { $0.prefix(8) }.sorted())")
        return true
      }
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
      let outcome = await devices[d].coordinator.sent(sent, for: flight.batch)
      note(d, "回复 \(flight.batch.names.map { $0.prefix(8) }.sorted())\(outcome.paused ? "，停下" : "")")
      return true
    }
  }
}

extension UUID {
  fileprivate var short: String { uuidString.prefix(8).lowercased() }
}
