import CueStore
import Foundation
import Testing

@testable import CueSync

/// 规则 3 跨设备：空任务只由宿主按它手上的数据收、走回收站；合并时有内容的一边赢；宿主收之前各台都只认有名的那件。
@Suite struct EmptyTaskSyncTests {
  let clock = ManualTiming()
  let devices = try! HostAndPhone()
  var mac: Rig { devices.mac }
  var phone: Rig { devices.phone }

  /// 宿主上一条干过活、有一件自己的空任务的会话。
  private func sessionWithItsTask(_ recorder: StateRecorder, _ id: String = "s1") async throws -> UUID {
    try await recorder.update(sessionID: id, state: .thinking, title: "会话")
    try await recorder.update(sessionID: id, state: .settled)
    return try #require(try await mac.store.sessionOwners([id])[id]?.task.id, "宿主补了一件空任务")
  }

  /// 审查 review-sync 发现 1：手机在后台放了一阵（没拉到 Mac 上的改动），打开就把一件有名任务交给这条会话，按手机上的旧数据把"空任务"清除；
  /// Mac 上那件已被起了名、加了一步。现在别的设备交任务时不动那件空的，只由宿主按它手上的数据收。
  @Test func 旧数据的手机交任务给会话_不删宿主已起名的那件() async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    let auto = try await sessionWithItsTask(recorder)
    try await devices.sync()
    #expect(try await phone.store.card(auto) != nil)

    try await mac.store.updateCard(auto) { $0.body = "重构登录" }
    let step = try await mac.store.createTask("先写测试", under: auto)
    try await devices.push(mac)

    let other = try await phone.store.createTask("修登录页")
    _ = try await phone.store.requestDelivery("交给你", to: SendTarget(kind: .piSession, name: "会话", ref: "s1"), on: "mac", card: other.id)
    try await devices.sync()

    let kept = try await mac.store.card(auto)
    #expect(kept?.body == "重构登录" && kept?.deletedAt == nil, "Mac 上已起名的那件被手机按旧数据清除")
    #expect(try await mac.store.card(step.id)?.parentID == auto, "那一步的父任务还在")
    #expect(try await mac.store.cueBoard().tasks.contains { $0.task.id == step.id || $0.task.id == auto }, "Cue 的看板上看得见这件事")
  }

  /// 审查 review-sync 发现 2 的后一半原来的写法假定两台各按自己的数据收"多余的空任务"。单一写者下同一个意图：
  /// 手机给那件空的起了名（还没传到），宿主随后因会话挂上了有名任务把它收进回收站：删的那一版更新，但合并时有名字的一边赢，名字两边都留着。
  @Test func 宿主收空任务时手机正给它起名_名字留着() async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    let empty = try await sessionWithItsTask(recorder)
    try await devices.sync()

    try await phone.store.updateCard(empty) { $0.body = "修登录页" }
    await nextMillisecond()
    let named = try await mac.store.createTask("登录页白屏")
    try await mac.store.bindSession("s1", to: named.id)
    #expect(try await mac.store.card(empty)?.deletedAt != nil, "宿主收进回收站，不清除")
    #expect(try await mac.store.trashedCards().allSatisfy { $0.id != empty }, "回收站不列空任务")
    try await devices.sync()

    for rig in [mac, phone] {
      let card = try await rig.store.card(empty)
      #expect(card?.body == "修登录页" && card?.deletedAt == nil, "起的名字该留着：\(String(describing: card))")
    }
  }

  /// 宿主收之前（宿主还没收到、或不在线）：手机把有名任务交给一条挂着空任务的会话，各台都只认有名的那件，空的不出卡、不计数。
  @Test func 宿主收空任务之前_手机上也只认有名的那件() async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    let empty = try await sessionWithItsTask(recorder)
    try await devices.sync()

    let named = try await phone.store.createTask("登录页白屏")
    try await phone.store.bindSession("s1", to: named.id)
    #expect(try await phone.store.card(empty)?.deletedAt == nil, "手机不动那件空的")
    #expect(try await phone.store.sessionOwners(["s1"])["s1"]?.task.id == named.id)
    #expect(try await devices.openTasks(of: "s1", on: phone).map(\.id) == [named.id])
    #expect(try await phone.store.taskCounts().values.reduce(0) { $0 + $1.open } == 1)

    try await devices.sync()
    #expect(try await mac.store.card(empty)?.deletedAt != nil, "宿主收到后收进回收站")
    #expect(try await devices.openTasks(of: "s1", on: mac).map(\.id) == [named.id])
  }

  /// 手机在那件空的下面加了一步（还没传到），宿主随后把它收进回收站。原来"下面新建了一步"算那件有内容，那件回来、那一步留在它下面；
  /// 现在一件任务有没有内容只看它自己的，父任务删了下面的一步提到上层：那件留在回收站（不是他删的，不列），那一步单独成一件。
  @Test func 宿主收空任务时手机正给它加一步_那一步提到上层_那件留在回收站() async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    let empty = try await sessionWithItsTask(recorder)
    try await devices.sync()

    let step = try await phone.store.createTask("先复现", under: empty)
    let named = try await mac.store.createTask("登录页白屏")
    try await mac.store.bindSession("s1", to: named.id)
    #expect(try await mac.store.card(empty)?.deletedAt != nil)
    try await devices.sync()

    for rig in [mac, phone] {
      let lifted = try await rig.store.card(step.id)
      #expect(try await rig.store.card(empty)?.deletedAt != nil, "那件回来了")
      #expect(try await !rig.store.trashedCards().contains { $0.id == empty }, "回收站列出宿主收的那件")
      #expect(lifted?.deletedAt == nil && lifted?.parentID == nil, "那一步没在上层")
    }
  }

  /// 审查 review-sync 发现 5："空"只看标题行的字：正文只有一张图（手机上拍了张截图记下要做的事）的任务算空，并入别的任务时整张被清除。
  /// 现在它算有名的：会话正做着它，再交别的有名任务给这条会话被拒，那张图留着。
  @Test func 只有一张图的任务不算空_会话占着它时不收() async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    let auto = try await sessionWithItsTask(recorder)
    let picture = "![](cuepad://file/" + String(repeating: "a", count: 64) + ".png)"
    try await mac.store.updateCard(auto) { $0.body = picture }
    let named = try await mac.store.createTask("修登录页")
    await #expect(throws: CueStoreError.self) { try await mac.store.bindSession("s1", to: named.id) }
    let kept = try await mac.store.card(auto)
    #expect(kept?.body == picture && kept?.deletedAt == nil, "只有一张图的任务被当成空的收掉了：\(String(describing: kept))")
  }

  /// 审查 review-sync（第四轮发现，规则 D 下已绿）：手机开新会话没开成（Mac 回了失败），为它建的空任务挂着。Mac 上有人给这件起了名；手机没拉到就把失败的那条撤回：
  /// discardUnusedEmptyTask 按手机上的旧数据判它"没用上、空的"，清除，Mac 上起的名字跟着没了。
  @Test func 旧数据的手机撤回没开成的会话_不删宿主已起名的那件() async throws {
    let executor = DeliveryExecutor(store: mac.store, hostID: "mac", timing: clock.timing, onIssue: { Issue.record("\($0)") }) { _, _ in
      .failed(ShownText("没登录"))
    }
    try await executor.start()
    let launch = try await phone.store.requestLaunch(LaunchRequest(project: Project.defaultID, prompt: "把登录页的报错改成中文", token: "t-1"), title: "新会话", on: "mac")
    let task = try #require(launch.cardID)
    try await devices.sync()
    let launchID = launch.id
    _ = try await eventually(mac.store, { try $0.deliveryRequest(launchID)?.status }) { $0 == .known(.failed) }
    try await devices.sync()
    #expect(try await phone.store.deliveryRequest(launchID)?.status == .known(.failed))

    try await mac.store.updateCard(task) { $0.body = "登录页报错改中文" }
    try await devices.push(mac)
    #expect(try await phone.store.withdrawFailedDelivery(launchID))
    try await devices.sync()
    let kept = try await mac.store.card(task)
    #expect(kept?.body == "登录页报错改中文", "Mac 上起了名的任务被手机按旧数据清除：\(String(describing: kept))")
    await executor.stop()
  }

  /// 审查 review-sync 查过、没问题的那条：手机把一件早已同步好的有名任务交给一条还没任务的历史会话。话先到，Mac 叫醒会话时补了一件空的；
  /// 话送到时那件有名任务的新绑定版本还在后台通道上，Mac 等它到了才绑，宿主随即把空的那件收进回收站。
  @Test func 手机把有名任务交给没任务的历史会话_话先到_宿主等卡到了挂上并收掉空的() async throws {
    let executor = DeliveryExecutor(store: mac.store, hostID: "mac", timing: clock.timing, onIssue: { Issue.record("\($0)") }) { _, _ in .succeeded }
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "s1", state: .ended, title: "旧会话")
    let named = try await phone.store.createTask("修登录页")
    try await devices.sync()

    let said = try await phone.store.requestDelivery("交给你", to: SendTarget(kind: .piSession, name: "旧会话", ref: "s1"), on: "mac", card: named.id)
    try await devices.push(phone, [.live])
    try await devices.pull(mac)
    try await recorder.update(sessionID: "s1", state: .thinking)
    try await executor.start()
    let saidID = said.id
    _ = try await eventually(mac.store, { try $0.deliveryRequest(saidID)?.status }) { $0 == .known(.succeeded) }
    try await devices.push(phone, [.bulk])
    try await devices.pull(mac)
    let open = try await devices.openTasks(of: "s1", on: mac)
    #expect(open.map(\.id) == [named.id], "Mac 上这条会话挂着 \(open.count) 件进行中的任务：\(open.map(\.body))")
    let shown = try await mac.store.names(of: [try #require(try await mac.store.allSessionStates().first { $0.sessionID == "s1" })])["s1"]?.title
    #expect(shown == "修登录页", "会话显示的名字：\(String(describing: shown))")
    await executor.stop()
  }
}
