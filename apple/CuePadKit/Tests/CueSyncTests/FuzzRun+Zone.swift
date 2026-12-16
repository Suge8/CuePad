import CloudKit
import CueStore
import Foundation

@testable import CueSync

/// 同步区被删（用户在 iCloud 设置里删了数据，或别处的代码删了区）：碰到的那台不该自己建区接着传，
/// 否则别台的旧令牌只换来 changeTokenExpired，追赶把"推过而新区里没有"的本机记录当成别处删的删掉。
/// 各台都要停下等用户决定；用户决定时这里只选"上传本机"（另一个选项清空本机，按决定丢是应当的，检验不了"不丢"）。
extension FuzzRun {
  func deleteZone() async throws {
    // 只守删区时服务器上还有的：别处在那之前删掉的，删除在路上、之后落库是照常同步。
    let onServer = await cloud.deleteZone()
    for d in devices.indices {
      let pushed = Set(try RawDB(devices[d].rig.fixture.url).rows("SELECT recordName FROM syncRecords WHERE pushedModifiedAt IS NOT NULL").map { $0[0] })
      guarded[d] = Set(try await snapshot(d).keys.filter { pushed.contains($0.id) && onServer.contains($0.id) })
    }
    log.append("\(log.count) —— 区被删 ——")
  }

  /// 停下等决定的这台，用户这一步有两成做出决定。
  func decideIfAsked(_ d: Int) async throws {
    guard await devices[d].coordinator.needsDecision != nil, dice.chance(20) else { return }
    try await decide(d)
  }

  /// 同 `CloudSync.resolve`：先停下这一代（在路上的拉取与上传等它们收尾，停着的协调器不记它们的结果），决定之后换一代接着同步。
  func decide(_ d: Int) async throws {
    guard let decision = await devices[d].coordinator.needsDecision else { return }
    let old = devices[d]
    await old.puller.stop()
    await old.pulling?.value
    // 重置同步记录也忘了本机还没发出去的删除：被删的从云上回来，同样是这个决定的结果。
    rewound.formUnion(try await snapshot(d).keys)
    rewound.formUnion(try RawDB(old.rig.fixture.url).rows("SELECT recordName, recordType FROM syncRecords").compactMap { row in
      Table(rawValue: row[1]).map { SyncKey(table: $0, id: row[0]) }
    })
    try await old.coordinator.resolve(.uploadLocal)
    devices[d] = device(d, rig: old.rig)
    guarded[d] = nil
    note(d, "用户决定（\(decision)）：上传本机，丢下在路上的 \(old.flights.map(\.stage.name))")
  }

  /// 同 `RecordSender.ready`：上传前对门槛，区不在而本机从没同步过就建区。
  func prepare(_ d: Int) async -> Bool {
    let coordinator = devices[d].coordinator
    if devices[d].preparedEpoch == (await coordinator.zoneEpoch) { return true }
    do {
      try await PeerFloor(zoneID: testZone).settle(cloud, coordinator: coordinator)
      devices[d].preparedEpoch = await coordinator.zoneEpoch
      devices[d].preparedFloor = await floorBorn()
      note(d, "对过门槛")
    } catch {
      note(d, "对门槛没成：\(error)")
    }
    return devices[d].preparedEpoch == (await coordinator.zoneEpoch)
  }

  private func floorBorn() async -> Date? {
    (try? await cloud.records([PeerFloor(zoneID: testZone).id]))?.first?.creationDate
  }

  /// 对过门槛的设备认了那时的区。云上还是那一个区（门槛的创建时刻没变），它就不该再把区当成不在（`zoneEpoch` 不该动）：
  /// 动了就是拿分不出先后的回答错认的（晚到的"没有门槛"、问的途中才换的生日），同步过的那台会平白问用户"iCloud 数据被重置"。
  func checkZoneMisses(_ d: Int) async {
    guard let prepared = devices[d].preparedEpoch, let floor = devices[d].preparedFloor else { return }
    guard await devices[d].coordinator.zoneEpoch != prepared, await floorBorn() == floor else { return }
    strayMisses.append("\(devices[d].name) 对过门槛之后区没换过，却把它当成不在了（第 \(log.count) 条记录时）")
    devices[d].preparedEpoch = nil
  }

  /// 区被删之后、这台的用户决定之前，本机知道在服务器上的记录（推过或拉到过的）除了自己删的一条不少：
  /// 只有这些会被追赶当成"别处删了"删掉；一条都没有的设备从没同步过，照常建区接着传。
  func checkGuarded(_ d: Int) throws {
    guard let kept = guarded[d] else { return }
    let db = RawDB(devices[d].rig.fixture.url)
    var present: Set<SyncKey> = []
    for table in watched { present.formUnion(try db.rows("SELECT id FROM \(table.rawValue)").map { SyncKey(table: table, id: $0[0]) }) }
    let lost = kept.subtracting(present)
    guard !lost.isEmpty else { return }
    losses.append("\(devices[d].name) 在用户决定之前丢了 \(lost.map { "\($0.table) \($0.id.prefix(8))" }.sorted())（第 \(log.count) 条记录时）")
    guarded[d]?.subtract(lost)
  }
}
