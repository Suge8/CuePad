import CueStore
import Foundation
import Synchronization
import Testing

@testable import CueSync

/// 规则 A 跨设备：别的设备只改卡，休眠由宿主收到卡之后自己判。
@Suite struct SessionSleepSyncTests {
  let clock = ManualTiming()
  let devices = try! HostAndPhone()
  var mac: Rig { devices.mac }
  var phone: Rig { devices.phone }

  @Test func 手机上点完成_宿主收到完成的卡后自己请休眠_手机不发结束() async throws {
    let handled = Mutex<[DeliveryRequest]>([])
    let executor = DeliveryExecutor(store: mac.store, hostID: "mac", timing: clock.timing, onIssue: { Issue.record("\($0)") }) { request, _ in
      handled.withLock { $0.append(request) }
      return .succeeded
    }
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "s1", state: .thinking, title: "会话")
    let task = try #require(try await mac.store.sessionOwners(["s1"])["s1"]?.task.id)
    try await mac.store.updateCard(task) { $0.body = "修登录页" }
    try await recorder.update(sessionID: "s1", state: .settled)
    try await devices.sync()
    try await executor.start()

    _ = try await phone.store.completeTask(task, stoppingBusy: true)
    #expect(try await phone.store.deliveryRequests().filter { $0.mode == .known(.end) }.isEmpty, "手机只改卡")
    try await devices.push(phone)
    try await devices.pull(mac)
    try await eventually("宿主收到完成后自己请随任务休眠并执行") { handled.withLock { $0.contains { $0.mode == .known(.end) } } }
    #expect(try await mac.store.deliveryRequests().allSatisfy { $0.status != .known(.failed) }, "没有一条判不过记成的失败")
    await executor.stop()
  }

  /// 别的设备清空回收站（永久删除了那件事）同步到宿主：宿主看到卡被清除，当场点名结束它名下手上再没事的活会话。
  @Test func 手机上清空回收站_宿主收到清除后点名结束那条会话() async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "s1", state: .thinking, title: "会话")
    let task = try #require(try await mac.store.sessionOwners(["s1"])["s1"]?.task.id)
    try await mac.store.updateCard(task) { $0.body = "修登录页" }
    try await devices.sync()

    try await phone.store.trashCard(task)
    try await phone.store.emptyTrash()
    #expect(try await phone.store.deliveryRequests().filter { $0.mode == .known(.end) }.isEmpty, "手机只改卡")
    try await devices.push(phone)
    try await devices.pull(mac)
    #expect(try await mac.store.card(task) == nil)
    #expect(try await mac.store.deliveryRequests(toSession: "s1").compactMap(\.end) == [.explicit])
  }

  /// 审查 review-life 第七轮发现 2 的跨设备那一种：手机把项目放进回收站、马上清除，宿主一次收到（卡直接没了）。那条只挂着宿主补的空任务、
  /// 闲着的会话原来被当成"从没挂过任务"，补一件到默认项目、留着。现在当场点名结束，不补。
  @Test func 手机清除项目_宿主一次收到_只挂着补的空任务的会话点名结束_不补到默认项目() async throws {
    let project = try await mac.store.createProject(name: "发布", color: "#000000")
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "s1", state: .settled, title: "会话", projectID: project.id, hosted: true)
    #expect(try await mac.store.sessionOwners(["s1"])["s1"] != nil, "前提：宿主补了一件空任务")
    try await devices.sync()
    try await phone.store.trashProject(project.id)
    try await phone.store.purgeProject(project.id)
    try await devices.push(phone)
    try await devices.pull(mac)
    #expect(try await mac.store.deliveryRequests(toSession: "s1").compactMap(\.end) == [.explicit])
    #expect(try await mac.store.sessionOwners(["s1"])["s1"] == nil, "不补到默认项目")
  }
}
