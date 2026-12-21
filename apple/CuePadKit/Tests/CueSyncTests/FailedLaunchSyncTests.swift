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

  /// 审查 review-sync 第五轮（头上绿，去掉"内容赢"变红）：没开成的开会话：宿主在同一次写入里判失败、把那句话写进卡。请求走实时通道先到手机，卡还在后台通道上；
  /// 手机看到失败就撤回，按它手上的空卡删掉为它建的那件（非宿主按旧数据删）。靠合并时的"内容赢"把那句话留住。
  @Test func 失败先到卡后到_手机撤回_宿主写进卡的那句话留着() async throws {
    let mac = devices.mac, phone = devices.phone
    let executor = DeliveryExecutor(store: mac.store, hostID: "mac", onIssue: { Issue.record("\($0)") }) { _, _ in
      .failed(ShownText("没登录"))
    }
    let launch = try await phone.store.requestLaunch(LaunchRequest(project: Project.defaultID, prompt: "把登录页的报错改成中文", token: "t-2"), title: "新会话", on: "mac")
    let task = try #require(launch.cardID)
    try await devices.sync()
    try await executor.start()
    let launchID = launch.id
    _ = try await eventually(mac.store, { try $0.deliveryRequest(launchID)?.status }) { $0 == .known(.failed) }
    try await devices.push(mac, [.live])
    try await devices.pull(phone)
    let blank = try await phone.store.card(task)?.body
    #expect(blank == "", "手机撤回时卡上应还是空的（卡还在后台通道上）")
    #expect(try await phone.store.withdrawFailedDelivery(launchID))
    try await devices.sync()

    for rig in [mac, phone] {
      let card = try await rig.store.card(task)
      #expect(card?.body == "把登录页的报错改成中文" && card?.deletedAt == nil, "手机撤回时卡上是 \(String(describing: blank))，之后：\(String(describing: card))")
    }
    await executor.stop()
  }

  /// 同一先后，卡上的内容换成宿主随后给它的置顶或 Cue 定时（这次开会话没带话），手机还没收到就撤回，按它手上的空卡删掉为它建的那件
  /// （"只由宿主写"的例外）：置顶在手机那边是真冲突、内容赢（`keepingContent`）；定时是对端新建的、救回那件（`restoreEmptiedParents`）。
  @Test(arguments: ["pin", "schedule"])
  func 失败后宿主给它置顶或挂定时_手机按旧数据撤回_那件留着(content: String) async throws {
    let mac = devices.mac, phone = devices.phone
    let executor = DeliveryExecutor(store: mac.store, hostID: "mac", onIssue: { Issue.record("\($0)") }) { _, _ in .failed(ShownText("没登录")) }
    let launch = try await phone.store.requestLaunch(LaunchRequest(project: Project.defaultID, prompt: nil, token: "t-3"), title: "新会话", on: "mac")
    let task = try #require(launch.cardID)
    try await devices.sync()
    try await executor.start()
    let launchID = launch.id
    _ = try await eventually(mac.store, { try $0.deliveryRequest(launchID)?.status }) { $0 == .known(.failed) }
    await executor.stop()
    try await devices.push(mac, [.live])
    try await devices.pull(phone)
    if content == "pin" {
      try await mac.store.updateCard(task) { $0.isPinned = true }
    } else {
      _ = try await mac.store.noteCueLine("明早看一眼", source: .you, remindAt: Date().addingTimeInterval(3600), task: task)
    }
    #expect(try await phone.store.withdrawFailedDelivery(launchID))
    #expect(try await phone.store.card(task)?.deletedAt != nil, "前提：手机按它手上的空卡删掉了为它建的那件")
    try await devices.sync()
    for store in [mac.store, phone.store] {
      #expect(try await store.card(task)?.deletedAt == nil, "宿主给的\(content == "pin" ? "置顶" : "定时")被手机按旧数据删掉")
    }
  }
}
