import CueStore
import Foundation
import Synchronization
import Testing

@testable import CueSync

/// 规则 D 跨设备：开会话的请求没开出会话，那件任务回到待办、那句话写回卡上。
@Suite struct FailedLaunchSyncTests {
  let devices = try! HostAndPhone()

  /// 审查 review-life 第五轮发现 1：手机删卡时开会话请求已传上去、Mac 还没领走（不在线、睡着、或删卡比领取快）。手机撤不掉本地记录，
  /// 原来也不发撤回：Mac 回来照常开出会话，让 Agent 把那句话做完。现在手机发一条带着这张卡的撤回，Mac 先办撤回、不开会话；那句话写回卡上。
  @Test func 手机删卡时开会话请求已传上去_Mac还没领走_回来后不开出来() async throws {
    let phone = devices.phone.store, mac = devices.mac.store
    let project = try await phone.createProject(name: "圆桌", color: "#111")
    try await devices.sync()
    let launch = try await phone.requestLaunch(LaunchRequest(project: project.id, prompt: "删掉旧的迁移脚本", token: "t1"), title: "圆桌", on: "mac")
    let task = try #require(launch.cardID)
    try await devices.push(devices.phone)

    try await phone.trashCard(task)
    try await devices.sync()
    let handled = Mutex<[String]>([])
    let executor = DeliveryExecutor(store: mac, hostID: "mac", onIssue: { Issue.record("\($0)") }) { request, _ in
      handled.withLock { $0.append(request.mode.rawValue) }
      return .succeeded
    }
    try await executor.start()
    try await eventually("Mac 办完撤回") {
      try await mac.deliveryRequests().contains { $0.mode == .known(.withdraw) && $0.status == .known(.succeeded) }
    }
    await executor.stop()
    #expect(handled.withLock { $0 }.isEmpty, "没开出会话")
    #expect(try await mac.deliveryRequest(launch.id) == nil)
    try await devices.sync()
    for store in [mac, phone] {
      let card = try await store.card(task)
      #expect(card?.body == "删掉旧的迁移脚本" && card?.deletedAt != nil && card?.startedAt == nil, "那句话写回卡上，卡留在回收站：\(String(describing: card))")
    }
  }
}
