import CueStore
import Foundation
import Testing

@testable import CueSync

/// 规则 2 跨设备：没任务的会话只由宿主补任务，别的设备对它说话不建任务。
@Suite struct SessionFillSyncTests {
  let clock = ManualTiming()
  let devices = try! HostAndPhone()
  var mac: Rig { devices.mac }
  var phone: Rig { devices.phone }

  /// 审查 review-sync 发现 2 原来的写法假定手机说话时也建一件、两边各按自己的数据收掉多余的，窗口里一件不剩、起的名字也没了。
  /// 单一写者下同一个意图：手机对它说话不建任务，宿主叫醒时补唯一的一件；手机给这件起名，两边都只有这一件、名字留着。
  @Test func 手机对没任务的会话说话不建任务_宿主叫醒时补一件_两边只有这一件且名字留着() async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "s1", state: .ended, title: "旧会话")
    try await devices.sync()

    _ = try await phone.store.requestDelivery("再看看", to: SendTarget(kind: .piSession, name: "旧会话", ref: "s1"), on: "mac")
    #expect(try await phone.store.sessionOwners(["s1"]).isEmpty, "手机只发话，不建任务")
    try await devices.push(phone, [.live])
    try await devices.pull(mac)
    try await recorder.update(sessionID: "s1", state: .thinking)
    let task = try #require(try await mac.store.sessionOwners(["s1"])["s1"]?.task.id, "宿主叫醒时补一件")
    try await devices.sync()

    try await phone.store.updateCard(task) { $0.body = "修登录页" }
    try await devices.sync()
    for rig in [mac, phone] {
      #expect(try await devices.openTasks(of: "s1", on: rig).map(\.body) == ["修登录页"])
    }
  }

  /// 审查 review-sync 发现 3：删掉任务时会话正有一句话在路上，删掉的事不能以一件没名字的任务换个编号回到进行中；话送完、这一轮答完就随任务休眠。
  @Test func 删掉任务时有话在路上_删掉的事不以空任务回来_话送完答完随任务休眠() async throws {
    let executor = DeliveryExecutor(store: mac.store, hostID: "mac", timing: clock.timing, onIssue: { Issue.record("\($0)") }) { _, _ in .succeeded }
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "s1", state: .thinking, title: "修登录页")
    let task = try #require(try await mac.store.sessionOwners(["s1"])["s1"]?.task.id)
    try await mac.store.updateCard(task) { $0.body = "修登录页" }
    try await recorder.update(sessionID: "s1", state: .settled)
    let said = try await mac.store.requestDelivery("再跑一遍测试", to: SendTarget(kind: .piSession, name: "修登录页", ref: "s1"), on: "mac")
    try await mac.store.trashCard(task)
    try await recorder.update(sessionID: "s1", state: .thinking)
    let back = try await devices.openTasks(of: "s1", on: mac)
    #expect(back.isEmpty, "删掉的事换成一件没名字的又出现了：\(back.map(\.id))")

    try await executor.start()
    let saidID = said.id
    _ = try await eventually(mac.store, { try $0.deliveryRequest(saidID)?.status }) { $0 == .known(.succeeded) }
    clock.advance(.milliseconds(1))
    try await recorder.update(sessionID: "s1", state: .settled)
    let ending = try await mac.store.deliveryRequests().contains { $0.mode == .known(.end) && $0.target.ref == "s1" }
    #expect(ending, "任务删了、话也送完了，会话该随任务休眠")
    await executor.stop()
  }
}
