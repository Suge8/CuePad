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

  /// 审查 review-sync 发现 6：会话休眠时在手机上给任务改名、接着对它说话：话走实时通道先到，Mac 叫醒会话开始这一轮时手上还是旧名字；
  /// 改名的卡走后台通道，在这一轮中途才到。宿主在一轮停下时（记下停下、发通知之前）再对齐一次：停下时问到的就是新名字
  /// （App 在停下时去问、先改名再记下停下，见 SendTargetTests 一轮停下时先对齐标题）。
  @Test func 休眠时在手机上改任务名再说话_话先到卡在这一轮中途到_这一轮停下时对齐到新名字() async throws {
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
    #expect(try await mac.store.titling(of: "s1") == .task("旧名"), "卡还没到：这一轮开始时按手上的旧名字")
    try await recorder.update(sessionID: "s1", state: .thinking, title: "旧名")
    try await devices.push(phone)
    try await devices.pull(mac)
    #expect(try await mac.store.card(task)?.body == "新名", "卡在这一轮中途到了")
    #expect(try await mac.store.titling(of: "s1") == .task("新名"), "这一轮停下时对齐到新名字")
    #expect(try await mac.store.deliveryRequests().allSatisfy { $0.config == nil }, "改名不写成请求，宿主在 Mac 上直接改")
  }
}
