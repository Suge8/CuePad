import CueStore
import Foundation
import Testing

@testable import CueSync

/// 规则 C 跨设备：会话标题只由宿主对齐，依据同步到它手上的卡。
@Suite struct SessionTitleSyncTests {
  let clock = ManualTiming()
  let devices = try! HostAndPhone()
  var mac: Rig { devices.mac }
  var phone: Rig { devices.phone }

  /// 审查 review-sync 发现 6：会话休眠时在手机上给任务改名、接着对它说话：话走实时通道先到，Mac 叫醒会话时按手上的旧名字比，不推；
  /// 改名的卡随后到，没人再推。现在宿主收到卡的变化就对齐。
  @Test func 休眠时在手机上改任务名再说话_话先到卡后到_宿主收到卡就对齐() async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "s1", state: .thinking, title: "旧名")
    try await recorder.update(sessionID: "s1", state: .settled)
    let task = try #require(try await mac.store.sessionOwners(["s1"])["s1"]?.task.id)
    try await mac.store.updateCard(task) { $0.body = "旧名" }
    try await recorder.end(sessionID: "s1")
    try await devices.sync()

    try await phone.store.updateCard(task) { $0.body = "新名" }
    _ = try await phone.store.requestDelivery("接着做", to: SendTarget(kind: .piSession, name: "旧名", ref: "s1"), on: "mac")
    #expect(try await phone.store.deliveryRequests().allSatisfy { $0.config == nil }, "手机不推名字")
    try await devices.push(phone, [.live])
    try await devices.pull(mac)
    try await recorder.update(sessionID: "s1", state: .thinking, title: "旧名")
    try await devices.push(phone)
    try await devices.pull(mac)
    #expect(try await mac.store.card(task)?.body == "新名")
    let renames = try await mac.store.deliveryRequests().compactMap { $0.config?.name }
    #expect(renames == ["新名"], "会话的名字没跟上任务的新名字：\(renames)")
  }
}
