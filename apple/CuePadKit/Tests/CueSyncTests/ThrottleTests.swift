import CloudKit
import CueStore
import Foundation
import Testing

@testable import CueSync

/// 正式版的故障：被 CloudKit 限流（429 带 Retry-After）后照样发拉取、门铃密钥，限流按设备算，越发被限得越久。
struct ThrottleTests {
  static let retryAfter = 1.0
  let directory = TestLibraries.makeDirectory()
  let mac = try! Fixture()
  let phone = try! Fixture()

  @Test func nothingReachesTheServerBeforeRetryAfterAndTheBacklogArrivesAfterwards() async throws {
    try await SharedCloud(directory: directory).saveZone()  // 先建好云的库文件：两台同时头一次打开会撞上切 WAL 的锁
    let macSync = connect(mac), phoneSync = connect(phone)
    for sync in [macSync, phoneSync] {
      await sync.start()
      try await sync.syncNow()
      await sync.push()
    }

    try JSONEncoder().encode(["until": Date.now.timeIntervalSince1970 + 60, "retryAfter": 1]).write(to: directory.appending(path: "throttle.json"))
    await #expect(throws: CKError.self) { try await macSync.syncNow() }
    try FileManager.default.removeItem(at: directory.appending(path: "throttle.json"))

    let card = try await mac.store.createCard(body: "限流时记的")
    let name = card.id.uuidString.lowercased()
    _ = await macSync.send(recordNames: [name])
    _ = try? await macSync.syncNow()
    _ = try? await macSync.relaySecret()
    await macSync.push()

    _ = try await eventually(mac.store, { try $0.pendingSync().saves.map(\.id) }, until: { !$0.contains(name) })
    try await phoneSync.syncNow()
    #expect(try await phone.store.card(card.id)?.body == "限流时记的")

    let early = try RawDB(directory.appending(path: "cloud.sqlite")).rows("""
      SELECT r.kind FROM requests r JOIN requests refused ON refused.result = '429'
      WHERE r.rowid > refused.rowid AND r.t < refused.t + refused.wait
      """).map { $0[0] }
    #expect(early == [], "Retry-After 到点前到了服务器的请求")

    await macSync.stop()
    await phoneSync.stop()
  }

  /// 门铃通着的 Mac 不按节奏拉：iCloud 断着时门铃响的那一拉没成，恢复后得自己补上，不等 Mac 上写回话攒下的长退避，
  /// 也不因为每次上传超时都带的重试时刻正好挡住自己那次重试就没了下文；断着时写的也随之传出。
  @Test func 只断iCloud时门铃响过_Mac还在写回话_恢复后拉到也传出() async throws {
    let floor = CKRecord(recordType: PeerFloor.recordType, recordID: PeerFloor(zoneID: CloudSync.zoneID).id)
    floor[PeerFloor.field] = CueStore.peerFloor as NSNumber
    let cloud = SimulatedCloud([floor])
    let macSync = CloudSync(store: mac.store) { cloud }, phoneSync = CloudSync(store: phone.store) { cloud }
    for sync in [macSync, phoneSync] {
      await sync.start()
      try await sync.syncNow()
      await sync.push()
    }
    let said = try await phone.store.createCard(body: "手机上说的")
    await phoneSync.push()

    await cloud.inject(pageSize: .max) { _ in .timedOut }
    await #expect(throws: CKError.self) { try await macSync.syncNow() }
    var replies: [String] = []
    try await eventually("上传的退避攒长了") {
      replies.append(try await mac.store.addCueMessage(.cue, text: "第 \(replies.count + 1) 段回话").id.uuidString.lowercased())
      try await Task.sleep(for: .milliseconds(400))
      return await macSync.coordinator.facts.holding.map { $0.until - .now > .seconds(25) } ?? false
    }
    await cloud.inject(pageSize: .max) { _ in nil }

    let restored = ContinuousClock.now
    try await eventually("拉到、传出") {
      guard try await mac.store.card(said.id) != nil else { return false }
      return await Set(replies).isSubset(of: cloud.saved)
    }
    #expect(ContinuousClock.now - restored < .seconds(20))
    await macSync.stop()
    await phoneSync.stop()
  }

  private func connect(_ device: Fixture) -> CloudSync {
    CloudSync(store: device.store) { [directory] in SharedCloud(directory: directory) }
  }
}
