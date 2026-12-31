import CueStore
import Foundation
import Testing

/// 规则 A 里牵涉投送与永久删除的几条：话在路上、刚送到等它开工（`caughtUp`）、卡被永久删除时点名结束。
extension SessionSleepTests {
  @Test func 有话在路上时任务收尾_话送完再休眠() async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("修登录")
    try await recorder.update(sessionID: "x", state: .settled, title: "修登录", hosted: true)
    try await store.bindSession("x", to: task.id)
    let said = try await store.requestDelivery("再跑一遍测试", to: target("x"), on: "mac")
    try await store.trashCard(task.id)
    #expect(try await ends("x").isEmpty)

    let executor = DeliveryExecutor(store: store, hostID: "mac", onIssue: { Issue.record("\($0)") }) { _, _ in .succeeded }
    try await executor.start()
    _ = try await eventually(store, { try $0.deliveryRequest(said.id)?.status }) { $0 == .known(.succeeded) }
    await executor.stop()
    #expect(try await ends("x").isEmpty, "刚送到、还没开工：等它答完")
    try await recorder.update(sessionID: "x", state: .thinking)
    #expect(try await ends("x").isEmpty)
    try await recorder.update(sessionID: "x", state: .settled)
    #expect(try await ends("x").count == 1, "那句话答完了，事已删：随任务休眠")
  }

  /// 审查 review-life 第五轮发现 4：送达记在这一轮跑完之后（OpenCode 的模板命令跑完才回；送达要核对的话核对晚于这一轮），
  /// 原来按"刚送到、还没开工"一直等，事做完了也不休眠。这一轮就是这句话开的（turnOpener），算了结。
  @Test(arguments: [DeliveryMode.command, .send])
  func 送达记在这一轮跑完之后_事做完照样休眠(mode: DeliveryMode) async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("修登录")
    try await recorder.update(sessionID: "x", state: .settled, title: "x", hosted: true)
    try await store.bindSession("x", to: task.id)
    let executor = DeliveryExecutor(store: store, hostID: "mac", onIssue: { Issue.record("\($0)") }) { request, _ in
      await nextMillisecond()
      _ = try? await recorder.update(sessionID: "x", state: .thinking, turnStartedAt: .now, turnOpener: TurnOpener(delivery: request.id, cue: false))
      _ = try? await recorder.update(sessionID: "x", state: .settled)
      return .succeeded
    }
    try await executor.start()
    let sent = try await store.requestDelivery(mode == .command ? "/review" : "再跑一遍测试", to: target("x"), on: "mac", mode: mode)
    _ = try await eventually(store, { try $0.deliveryRequest(sent.id)?.status }) { $0 == .known(.succeeded) }
    await executor.stop()

    try await store.setStatus(task.id, .done)
    #expect(try await ends("x").count == 1, "这一轮已经跑完、事也做完了：该随任务休眠，却按'刚送到还没开工'一直等")
  }

  /// 审查 review-life 第七轮发现 4：说的话送到 30 秒后会话还没开工（开工回报晚到），原来也算了结：事已做完时宿主请它休眠，
  /// Mac 领取时照样结束它，这句话没人处理。说的话一定开一轮，只等状态变化，宽限只给斜杠命令。
  @Test func 说的话送到后过了宽限还没开工_事已做完_不休眠_开工答完再休眠() async throws {
    let clock = ManualTiming()
    let store = try Fixture(timing: clock.timing).store
    let recorder = StateRecorder(store: store, hostID: "mac", timing: clock.timing, bootID: TestBoot.id)
    let task = try await store.createTask("修登录")
    try await recorder.update(sessionID: "x", state: .settled, title: "x", hosted: true)
    try await store.bindSession("x", to: task.id)
    let executor = DeliveryExecutor(store: store, hostID: "mac", timing: clock.timing, onIssue: { Issue.record("\($0)") }) { _, _ in .succeeded }
    try await executor.start()
    let sent = try await store.requestDelivery("再跑一遍测试", to: target("x"), on: "mac")
    _ = try await eventually(store, { try $0.deliveryRequest(sent.id)?.status }) { $0 == .known(.succeeded) }
    await executor.stop()
    #expect(try await store.hostWatch(on: "mac").catchingUp.isEmpty, "说的话不按时间跟")
    try await store.setStatus(task.id, .done)
    clock.advance(.seconds(DeliveryRequest.startGrace + 1))
    _ = try store.launchMac(host: "mac", bootID: TestBoot.id) { _ in true }
    func ends() async throws -> Int { try await store.deliveryRequests(toSession: "x").filter { $0.mode == .known(.end) }.count }
    #expect(try await ends() == 0, "过了 30 秒宿主再判一遍：还没开工，不休眠")
    let session = try #require(try await store.sessionState("x")), delivered = try await store.deliveryRequest(sent.id)
    #expect(DeliveryShown.phase(of: delivered, for: session, at: .always(at: clock.now)) == .inTransit(.sending), "还没读到，界面上仍算在路上：不随时间变，不用到期刷新")
    try await recorder.update(sessionID: "x", state: .thinking)
    try await recorder.update(sessionID: "x", state: .settled)
    #expect(try await ends() == 1, "开工答完：随任务休眠")
  }

  /// 审查 review-sync 第五轮附带的疑点：不开新一轮的斜杠命令（/name）送到之后会话状态不变，原来一直算"刚送到"：不休眠，没任务时还被补一件。
  /// 送到之后过了宽限还没动静就算了结，宿主到期再判（`followHostedSessions`）。
  @Test func 不开新一轮的命令送到之后_过了宽限_事做完的会话休眠() async throws {
    let clock = ManualTiming()
    let store = try Fixture(timing: clock.timing).store
    let recorder = StateRecorder(store: store, hostID: "mac", timing: clock.timing)
    let task = try await store.createTask("修登录")
    try await recorder.update(sessionID: "x", state: .settled, title: "x", hosted: true)
    try await store.bindSession("x", to: task.id)
    let executor = DeliveryExecutor(store: store, hostID: "mac", timing: clock.timing, onIssue: { Issue.record("\($0)") }) { _, _ in .succeeded }
    try await executor.start()
    let sent = try await store.requestDelivery("/name 修登录", to: target("x"), on: "mac", mode: .command)
    _ = try await eventually(store, { try $0.deliveryRequest(sent.id)?.status }) { $0 == .known(.succeeded) }
    await executor.stop()
    let initial = try await store.hostWatch(on: "mac")
    #expect(initial.catchingUp == ["x"], "刚送到：等它开工")
    let following = Task { [store] in try await store.followHostedSessions(from: initial) }
    defer { following.cancel() }
    try await store.setStatus(task.id, .done)
    #expect(try await store.deliveryRequests(toSession: "x").filter { $0.mode == .known(.end) }.isEmpty, "宽限里先不动")
    clock.advance(.seconds(DeliveryRequest.startGrace))
    try await eventually("过了宽限，随任务休眠") { try await store.deliveryRequests(toSession: "x").contains { $0.mode == .known(.end) } }
  }

  /// 审查 review-life 第五轮发现 5：会话在干活时删掉那件事，这一轮还没完就清空了回收站（或别的设备清空后同步来）：卡没了，宿主当它从没挂过任务，
  /// 不动它（第六轮之后还会补一件空任务，删掉的事换个编号回来）。永久删除是他明确不要了：宿主当场点名结束它，停下正在跑的这一轮。
  @Test(arguments: ["emptyTrash", "purge", "project"])
  func 会话在干活时删掉那件事再永久删除_宿主当场点名结束它(how: String) async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let project = try await store.createProject(name: "发布", color: "#000000")
    let task = try await store.createTask("修登录", in: project.id)
    try await recorder.update(sessionID: "x", state: .settled, title: "x", projectID: project.id, hosted: true)
    try await store.bindSession("x", to: task.id)
    try await recorder.update(sessionID: "x", state: .thinking)
    switch how {
    case "emptyTrash":
      try await store.trashCard(task.id)
      #expect(try await ends("x").isEmpty, "放进回收站：等它干完这一轮")
      try await store.emptyTrash()
    case "purge":
      try await store.trashCard(task.id)
      try await store.purgeCard(task.id)
    default:
      try await store.trashProject(project.id)
      try await store.purgeProject(project.id)
    }
    #expect(try await store.card(task.id) == nil, "前提：卡已永久删除")
    #expect(try await ends("x").map(\.end) == [.explicit], "永久删除：当场点名结束")
    #expect(try await store.sessionOwners(["x"])["x"] == nil, "不补空任务")
  }

  /// 审查 review-life 第七轮发现 2：会话只挂着宿主补的空任务、在干活时清除它所在的项目：原来空卡被清除不算"永久删除"，宿主当它从没挂过任务，
  /// 在默认项目里补一件新的空任务、接着跑，这一轮停下后也不休眠。永久删除挂着会话的卡，不论有没有内容，都当场点名结束。
  @Test func 会话只挂着补的空任务时清除它所在的项目_宿主当场点名结束它_不补() async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let project = try await store.createProject(name: "发布", color: "#000000")
    try await recorder.update(sessionID: "x", state: .settled, title: "x", projectID: project.id, hosted: true)
    #expect(try await store.sessionOwners(["x"])["x"] != nil, "前提：宿主补了一件空任务")
    try await recorder.update(sessionID: "x", state: .thinking)
    try await store.trashProject(project.id)
    #expect(try await ends("x").isEmpty, "放进回收站：等它干完这一轮")
    try await store.purgeProject(project.id)
    #expect(try await ends("x").map(\.end) == [.explicit], "永久删除：当场点名结束")
    #expect(try await store.sessionOwners(["x"])["x"] == nil, "不在默认项目里补一件")
  }

  /// 宿主收掉一件从没上传过的空任务（被有名的盖住）不是他不要那条会话：那件离开看板、回收站不列，会话不结束。
  @Test func 宿主收掉会话上从没上传过的空任务_会话不结束() async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    try await recorder.update(sessionID: "x", state: .thinking, title: "x", hosted: true)
    try await recorder.update(sessionID: "x", state: .settled)
    let empty = try #require(try await store.sessionOwners(["x"])["x"]?.task.id)
    let named = try await store.createTask("修登录")
    try await store.bindSession("x", to: named.id)
    #expect(try await store.card(empty)?.deletedAt != nil, "宿主收了补的那件")
    #expect(try await store.sessionOwners(["x"])["x"]?.task.id == named.id, "看板上 x 做的是修登录")
    #expect(try await !store.trashedCards().contains { $0.id == empty }, "不是他删的：回收站不列")
    #expect(try await ends("x").isEmpty)
  }

  @Test func Mac领取时又有事做了_随任务休眠作罢_不记失败() async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("修登录")
    try await recorder.update(sessionID: "x", state: .settled, title: "修登录", hosted: true)
    try await store.bindSession("x", to: task.id)
    try await store.setStatus(task.id, .done)
    let end = try #require(try await ends("x").first)
    try RawDB(fixture.url).exec("UPDATE cards SET completedAt = NULL WHERE id = '\(task.id.uuidString.lowercased())'")

    let seen = Seen()
    let executor = executor(ending: recorder, seen: seen)
    try await executor.start()
    try await eventually("那条随任务休眠没了") { try await store.deliveryRequest(end.id) == nil }
    await executor.stop()
    #expect(await seen.modes.isEmpty, "手上又有没做完的事：不结束，也不留一条失败")
  }

  /// 审查 review-life 第五轮的对照（头上就绿）：随任务休眠还挂着（没被领走）时他又对它说话，按规则 B 重开那件事，挂着的那条作罢；
  /// 带着别的卡说话时那张卡要等送达才挂上，写入时不作罢，Mac 领取时按"有话在路上"作罢（stillSleeps）。两样都不该真的结束它。
  @Test(arguments: [false, true])
  func 正要休眠时他又说话_随任务休眠作罢(withCard: Bool) async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("修登录")
    let other = try await store.createTask("登录页白屏")
    try await recorder.update(sessionID: "x", state: .settled, title: "x", hosted: true)
    try await store.bindSession("x", to: task.id)
    try await store.setStatus(task.id, .done)
    #expect(try await ends("x").filter(\.isOpen).count == 1)
    let said = try await store.requestDelivery("还有个问题", to: target("x"), on: "mac", card: withCard ? other.id : nil)
    if !withCard { #expect(try await ends("x").filter(\.isOpen).isEmpty, "他又说话了：挂着的随任务休眠该作罢") }

    let seen = Seen()
    let executor = DeliveryExecutor(store: store, hostID: "mac", onIssue: { Issue.record("\($0)") }) { request, _ in
      await seen.add(request)
      return .succeeded
    }
    try await executor.start()
    _ = try await eventually(store, { try $0.deliveryRequest(said.id)?.status }) { $0 == .known(.succeeded) }
    await executor.stop()
    #expect(await seen.modes == ["send"], "挂着的随任务休眠没作罢，Mac 先结束了它")
    #expect(try await store.card(withCard ? other.id : task.id)?.status == .inProgress)
  }
}
