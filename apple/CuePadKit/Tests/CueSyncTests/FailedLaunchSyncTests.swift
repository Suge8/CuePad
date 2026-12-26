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

  /// 同一件事另一种先后：撤回走实时通道先到 Mac，删卡还在后台通道上。审查 review-sync 第十轮发现 1：摘过来的"带的卡已不在当没带"
  /// 让撤回丢了这张卡，Mac 当成"他撤回了一句话"，把他删的那件当没用上的空任务收了（回收站不列、七天后清），那句话只留在一张"两个版本"上；
  /// 摘之前 Mac 办撤回时又把那句话写回卡上，晚于删卡、后写的赢，删掉的那件回到看板。现在撤回带着卡，Mac 只撤请求，那句话随删卡同步过来。
  @Test func 手机删卡时开会话请求已传上去_撤回先到Mac删卡后到_那件留在回收站_那句话在上面() async throws {
    let phone = devices.phone.store, mac = devices.mac.store
    let project = try await phone.createProject(name: "圆桌", color: "#111")
    try await devices.sync()
    let launch = try await phone.requestLaunch(LaunchRequest(project: project.id, prompt: "删掉旧的迁移脚本", token: "t1"), title: "圆桌", on: "mac")
    let task = try #require(launch.cardID)
    try await devices.push(devices.phone)
    try await devices.pull(devices.mac)

    await nextMillisecond()
    try await phone.trashCard(task)
    let withdraw = try await phone.deliveryRequests().first { $0.mode == .known(.withdraw) }
    #expect(withdraw?.cardID == task, "撤回带着这张卡：\(String(describing: withdraw?.cardID))")
    try await devices.push(devices.phone, [.live])
    try await devices.pull(devices.mac)
    let handled = Mutex<[String]>([])
    let executor = DeliveryExecutor(store: mac, hostID: "mac", onIssue: { Issue.record("\($0)") }) { request, _ in
      handled.withLock { $0.append(request.mode.rawValue) }
      return .succeeded
    }
    try await executor.start()
    try await eventually("Mac 办完撤回") {
      try await mac.deliveryRequests().contains { $0.mode == .known(.withdraw) && !$0.isOpen }
    }
    await executor.stop()
    #expect(handled.withLock { $0 }.isEmpty, "开出了会话")
    try await devices.sync()

    for (name, rig) in [("mac", devices.mac), ("phone", devices.phone)] {
      let card = try await rig.store.card(task)
      let copies = try RawDB(rig.fixture.url).rows("SELECT body, quote(deletedAt) FROM cards WHERE conflictOf = '\(task.uuidString.lowercased())'")
      #expect(card?.deletedAt != nil, "\(name)：他删的那件回到了看板上")
      #expect(card?.body == "删掉旧的迁移脚本", "\(name)：那句话没写在卡上：\(String(describing: card?.body))")
      #expect(try await rig.store.trashedCards().contains { $0.id == task }, "\(name)：回收站里没列他删的那件")
      #expect(copies.isEmpty, "\(name)：多出冲突副本 \(copies)")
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

  private func phoneOpens(_ said: String?, card: UUID? = nil, _ intent: SessionLaunchIntent = .new) async throws -> DeliveryRequest {
    await nextMillisecond()
    return try await devices.phone.store.requestLaunch(
      LaunchRequest(project: Project.defaultID, prompt: said, token: UUID().uuidString), title: "", on: "mac", card: card, intent: intent)
  }

  /// `cardLate`：「没开成」走实时通道先到手机，写了那句话的卡还在后台通道上，手机上那件还空着。
  private func fails(_ launch: DeliveryRequest, cardLate: Bool = false) async throws {
    try await devices.sync()
    let mac = devices.mac.store
    let executor = DeliveryExecutor(store: mac, hostID: "mac", onIssue: { Issue.record("\($0)") }) { _, _ in .failed(ShownText("没登录")) }
    try await executor.start()
    _ = try await eventually(mac, { try $0.deliveryRequest(launch.id)?.status }) { $0 == .known(.failed) }
    await executor.stop()
    if cardLate { try await devices.push(devices.mac, [.live]); try await devices.pull(devices.phone) } else { try await devices.sync() }
    let phone = devices.phone.store
    #expect(try await phone.deliveryRequest(launch.id)?.status == .known(.failed), "前提")
    #expect(try await phone.card(try #require(launch.cardID))?.body.isEmpty == cardLate, "前提")
  }

  private func bodies() async throws -> [[String]] {
    try await devices.sync()
    var bodies: [[String]] = []
    for store in [devices.mac.store, devices.phone.store] { bodies.append(try await store.tasks(.todo, .inProgress).flatMap(\.tasks).map(\.body)) }
    return bodies
  }

  @Test(arguments: [true, false]) func 手机从输入框开没开成_在看板上再开_那句仍说出去(cardLate: Bool) async throws {
    let first = try await phoneOpens("修乱序")
    try await fails(first, cardLate: cardLate)
    #expect(try await phoneOpens(nil, card: first.cardID, .replacing(first.id)).launch?.prompt == "修乱序")
  }

  @Test(arguments: [true, false]) func 手机在输入框里改了话再发_又没开成_两台都是现在这句(cardLate: Bool) async throws {
    let first = try await phoneOpens("修乱序")
    try await fails(first, cardLate: cardLate)
    let second = try await phoneOpens("先看日志", .replacing(first.id))
    #expect(second.cardID == first.cardID)
    #expect(try await bodies() == [[""], [""]])
    try await fails(second)
    #expect(try await bodies() == [["先看日志"], ["先看日志"]])
  }

  /// 手机等不到、确认再开时改了话；Mac 醒来两条一起领，都没开成。
  @Test func 两次都没开成_任务上是后一次说的() async throws {
    let first = try await phoneOpens("修乱序")
    try await devices.sync()
    let second = try await phoneOpens("先看日志", .repeatingConfirmed(first.id))
    try await devices.push(devices.phone, [.live])
    try await devices.pull(devices.mac)
    try await fails(second)
    #expect(try await devices.mac.store.deliveryRequest(first.id)?.status == .known(.failed), "前提")
    #expect(try await bodies() == [["先看日志"], ["先看日志"]])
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

  /// 审查 review-life 第七轮（复核）：撤回在 Mac 领走开会话之后才到：会话已开出来，照规则 A 随删掉的事收（这一轮停下后休眠），不再开第二条；
  /// 卡留在回收站。
  @Test func 撤回在Mac领走开会话之后才到_会话照规则A收() async throws {
    let phone = devices.phone.store, mac = devices.mac.store
    let project = try await phone.createProject(name: "圆桌", color: "#111")
    try await devices.sync()
    let launch = try await phone.requestLaunch(LaunchRequest(project: project.id, prompt: "删掉旧的迁移脚本", token: "t1"), title: "圆桌", on: "mac")
    let task = try #require(launch.cardID)
    try await devices.sync()

    let handled = Mutex<[String]>([])
    let recorder = StateRecorder(store: mac, hostID: "mac")
    let executor = DeliveryExecutor(store: mac, hostID: "mac", onIssue: { Issue.record("\($0)") }) { request, _ in
      handled.withLock { $0.append(request.mode.rawValue) }
      if request.mode == .known(.start) {
        _ = try? await recorder.update(sessionID: "s1", state: .thinking, title: "圆桌", projectID: project.id, launchToken: "t1", hosted: true)
      }
      return .succeeded
    }
    try await executor.start()
    _ = try await eventually(mac, { try $0.deliveryRequest(launch.id)?.status }) { $0 == .known(.succeeded) }
    #expect(try await mac.card(task)?.piSessionID == "s1", "前提：会话开出来、挂上那件")

    try await phone.trashCard(task)
    let withdraws = try await phone.deliveryRequests().filter { $0.mode == .known(.withdraw) }
    try await devices.sync()
    try await eventually("Mac 办了撤回") {
      try await mac.deliveryRequests().contains { $0.mode == .known(.withdraw) && !$0.isOpen }
    }
    try await recorder.update(sessionID: "s1", state: .settled)
    try await eventually("这一轮停下后随删掉的事休眠") { handled.withLock { $0.contains("end") } }
    await executor.stop()
    try await devices.sync()
    var lines = ["Mac 办过的：\(handled.withLock { $0 })", "手机删卡时发的撤回：\(withdraws.count) 条"]
    for (name, store) in [("Mac", mac), ("手机", phone)] {
      let card = try await store.card(task)
      let withdraw = try await store.deliveryRequests().first { $0.mode == .known(.withdraw) }
      lines.append("\(name)：卡 deletedAt=\(card?.deletedAt != nil) piSessionID=\(String(describing: card?.piSessionID)) startedAt=\(card?.startedAt != nil) 正文「\(card?.body ?? "")」；撤回 \(String(describing: withdraw?.status)) \(withdraw?.failure.map { "\($0)" } ?? "")")
    }
    #expect(handled.withLock { $0.filter { $0 == "start" }.count } == 1, "只开一条")
    let macCard = try await mac.card(task), phoneCard = try await phone.card(task)
    #expect(macCard?.deletedAt != nil && phoneCard?.deletedAt != nil, "卡留在回收站：\(lines)")
  }
}
