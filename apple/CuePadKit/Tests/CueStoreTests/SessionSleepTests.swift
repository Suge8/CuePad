import CueStore
import Foundation
import Testing

/// 规则 A：活着的会话手上没有没做完的事、没有话在路上、又不在干活，就随任务休眠；只由宿主判、宿主执行。
@Suite struct SessionSleepTests {
  let fixture = try! Fixture()
  var store: CueStore { fixture.store }

  private func target(_ id: String) -> SendTarget { SendTarget(kind: .piSession, name: id, ref: id) }

  private func ends(_ session: String) async throws -> [DeliveryRequest] {
    try await store.deliveryRequests(toSession: session).filter { $0.mode == .known(.end) }
  }

  private actor Seen {
    var modes: [String] = []
    func add(_ request: DeliveryRequest) { modes.append(request.mode.rawValue) }
  }

  private func executor(ending recorder: StateRecorder, seen: Seen? = nil) -> DeliveryExecutor {
    DeliveryExecutor(store: store, hostID: "mac", onIssue: { Issue.record("\($0)") }) { request, _ in
      await seen?.add(request)
      if request.mode == .known(.end), let ref = request.target.ref { try? await recorder.end(sessionID: ref, confirming: request.coveredEndRequests) }
      return .succeeded
    }
  }

  @Test(arguments: ["send", "bind"])
  func 把任务交给另一条会话_换下来的那条按同一判定收(path: String) async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("修登录")
    for id in ["x", "y"] { try await recorder.update(sessionID: id, state: .settled, title: id, hosted: true) }
    try await store.bindSession("x", to: task.id)
    if path == "bind" {
      try await store.bindSession("y", to: task.id)
    } else {
      let executor = DeliveryExecutor(store: store, hostID: "mac", onIssue: { Issue.record("\($0)") }) { _, _ in .succeeded }
      try await executor.start()
      let sent = try await store.requestDelivery("接着修登录", to: target("y"), on: "mac", card: task.id)
      _ = try await eventually(store, { try $0.deliveryRequest(sent.id)?.status }) { $0 == .known(.succeeded) }
      await executor.stop()
    }
    #expect(try await store.card(task.id)?.piSessionID == "y")
    #expect(try await store.sessionOwners(["x"])["x"] == nil)
    #expect(try await ends("x").count == 1, "x 闲着、手上没事了：随之休眠")
  }

  @Test func 解除绑定_闲着的会话随之休眠() async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("修登录")
    try await recorder.update(sessionID: "x", state: .settled, title: "x", hosted: true)
    try await store.bindSession("x", to: task.id)
    try await store.unbindSession(from: task.id)
    #expect(try await ends("x").count == 1)
  }

  private let asking = Question(promptID: "p-1", kind: .confirm, text: "先修哪一个？")

  /// 会话做完过一件旧事，之后挂上修登录（`how` 决定修登录怎么离开它：解绑，或交给另一条会话 y）。
  private func sessionThatFinishedOldWork(then how: String, while state: WorkState) async throws -> (recorder: StateRecorder, old: UUID) {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let old = try await store.createTask("旧事")
    let task = try await store.createTask("修登录")
    for id in ["x", "y"] { try await recorder.update(sessionID: id, state: .settled, title: id, hosted: true) }
    try await store.bindSession("x", to: old.id)
    try await store.setStatus(old.id, .done)
    try await store.bindSession("x", to: task.id)
    #expect(try await ends("x").isEmpty)
    try await recorder.update(sessionID: "x", state: state, question: state == .waitingForUser ? asking : nil)
    if how == "unbind" { try await store.unbindSession(from: task.id) } else { try await store.bindSession("y", to: task.id) }
    return (recorder, old.id)
  }

  /// 审查 review-life 第五轮发现 2a：最近那件被解绑、它正在问他：会话自成一件事，补一件，不休眠。
  @Test func 解绑时会话正在问他_它早先做完过别的事_不该随之休眠() async throws {
    _ = try await sessionThatFinishedOldWork(then: "unbind", while: .waitingForUser)
    #expect(try await ends("x").isEmpty, "x 正在问他，被请随任务休眠")
    let own = try #require(try await store.sessionOwners(["x"])["x"]?.task, "x 在用（在问他），却没有任务")
    #expect(own.body.isEmpty)
  }

  /// 审查 review-life 第五轮发现 2b：最近那件被解绑、它在干活：当场补一件；停下来问他时进等你的是补的那件，不重开早先做完的旧事。
  @Test func 解绑时会话在干活_停下来问他_不该重开它早先做完的另一件事() async throws {
    let (recorder, old) = try await sessionThatFinishedOldWork(then: "unbind", while: .thinking)
    try await recorder.update(sessionID: "x", state: .waitingForUser, question: asking)
    #expect(try await store.card(old)?.status == .done, "问的是修登录那件的事，早先做完的旧事被重开、进了等你")
    #expect(try await store.sessionOwners(["x"])["x"]?.task.body.isEmpty == true)
  }

  /// 最近那件交给了别的会话：在干活就等这一轮停下；停下来问他也休眠，不重开早先做完的旧事。
  @Test func 交走时会话在干活_停下来问他_休眠_不重开旧事() async throws {
    let (recorder, old) = try await sessionThatFinishedOldWork(then: "hand", while: .thinking)
    #expect(try await ends("x").isEmpty, "在干活：等这一轮停下")
    try await recorder.update(sessionID: "x", state: .waitingForUser, question: asking)
    #expect(try await store.card(old)?.status == .done)
    #expect(try await ends("x").count == 1, "这件事已经不归它：停下来要人看也休眠")
    #expect(try await store.sessionOwners(["x"])["x"]?.task.id == old, "不补，它名下只有做完的旧事")
  }

  /// 最近那件被解绑、它闲着：休眠；他随后不带卡对它说话，不重开早先做完的旧事（会话又在用了，宿主给它补一件）。
  @Test func 解绑后闲着的会话休眠_他再对它说话_不重开旧事() async throws {
    let (_, old) = try await sessionThatFinishedOldWork(then: "unbind", while: .settled)
    #expect(try await ends("x").count == 1)
    _ = try await store.requestDelivery("还有个问题", to: target("x"), on: "mac")
    #expect(try await store.card(old)?.status == .done, "说话只重开最近离开它的、做完的那件")
    #expect(try await ends("x").filter(\.isOpen).isEmpty, "又在用：随任务休眠作罢")
    #expect(try await store.sessionOwners(["x"])["x"]?.task.body.isEmpty == true, "补一件")
  }

  /// 审查 review-life 第五轮发现 3：Cue 值班、这题归 Cue 答时他把事点完成，宿主等 Cue；随后 Cue 不再值班（关掉、出错、它的 Mac 离线）或档位改了，
  /// 题归他了：宿主（Cue 不在这台上）再判一次，重开那件事进等你（原来没人再判：会话活着、在问他、哪里都看不见）。
  @Test(arguments: ["off", "error", "offline", "tier"])
  func 等Cue答的那题_Cue不再答之后_宿主再判_重开那件事(change: String) async throws {
    _ = try store.launchMac(host: "mac", bootID: "boot-1") { _ in true }
    try await store.recordMacPresence(host: "cue-mac") { true }
    try await store.recordMacAgents(host: "cue-mac", name: nil, [MacAgent(kind: .pi, model: nil, models: [])])
    try await store.enableCue(on: "cue-mac", moving: true)
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("修登录")
    try await recorder.update(sessionID: "x", state: .settled, title: "x", hosted: true)
    try await store.bindSession("x", to: task.id)
    try await store.setTier(.full, of: "x")
    try await recorder.update(sessionID: "x", state: .waitingForUser, question: asking)
    #expect(try await store.sessionState("x")?.waitsForCue(try await store.cueDuty()) == true, "前提：这题归 Cue")
    let initial = try await store.hostWatch(on: "mac")
    #expect(initial.waitingForCue == ["x"])
    let following = Task { [store] in try await store.followHostedSessions(from: initial) }
    defer { following.cancel() }
    try await store.setStatus(task.id, .done)
    #expect(try await ends("x").isEmpty, "Cue 正要答：先不动")

    switch change {
    case "off": try await store.updateCueProfile { $0.enabledAt = nil }
    case "error": try await store.setCueState(.error, detail: "额度用完")
    case "offline": try await store.recordMacPresence(host: "cue-mac") { false }
    default: try await store.setTier(.yours, of: "x")
    }
    #expect(try await store.sessionState("x")?.waitsForCue(try await store.cueDuty()) == false, "前提：题归他了")
    try await eventually("那件事重开进等你") { try await store.card(task.id)?.status == .inProgress }
    #expect(try await ends("x").filter(\.isOpen).isEmpty)
    #expect(try await store.cueTally().held.contains(task.id))
  }

  @Test(arguments: ["settled", "error", "interrupted"])
  func Cue叫醒做完的事的会话_这一轮不论怎么收场都有人收(ending: String) async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("修登录")
    try await recorder.update(sessionID: "x", state: .settled, title: "修登录", hosted: true)
    try await store.bindSession("x", to: task.id)
    let executor = executor(ending: recorder)
    try await executor.start()
    try await store.setStatus(task.id, .done)
    _ = try await eventually(store, { try $0.sessionState("x")?.state }) { $0 == .known(.ended) }
    await executor.stop()

    let cue = try await store.requestDelivery("再确认一下登录页", to: target("x"), on: "mac", cue: true)
    try await store.deleteDelivery(cue.id)
    try await recorder.update(sessionID: "x", state: .thinking, turnOpener: TurnOpener(delivery: cue.id, cue: true))
    switch ending {
    case "settled": try await recorder.update(sessionID: "x", state: .settled)
    case "error": try await recorder.update(sessionID: "x", state: .error, failure: .quota)
    default: try await recorder.exited(sessionID: "x", spoke: true)
    }
    let reopened = try await store.card(task.id)?.status != .done
    let sleeping = try await ends("x").contains(where: \.isOpen)
    #expect(ending == "settled" ? sleeping && !reopened : reopened && !sleeping, "答完了就休眠；出错、被打断的要他看：重开那件事")
  }

  @Test(arguments: ["trash", "archive", "cueDone"], [WorkState.thinking, .compacting, .delegating])
  func 会话正在跑时任务收尾_这一轮干完再休眠(action: String, running: WorkState) async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("修登录")
    try await recorder.update(sessionID: "x", state: .settled, title: "修登录", hosted: true)
    try await store.bindSession("x", to: task.id)
    try await recorder.update(sessionID: "x", state: running, turnOpener: TurnOpener(delivery: UUID(), cue: false))
    switch action {
    case "trash": try await store.trashCard(task.id)
    case "archive": _ = try await store.archive(task.id)
    default: _ = try await store.finishTask(task.id, evidence: ["改好了"])
    }
    #expect(try await ends("x").isEmpty, "\(running.rawValue) 中不请休眠（bridge.end 会当场停掉这一轮）")
    #expect(try await store.tasks(.todo, .inProgress).flatMap(\.tasks).allSatisfy { $0.piSessionID != "x" }, "也不补一件空任务顶上")

    try await recorder.update(sessionID: "x", state: .settled)
    #expect(try await ends("x").count == 1, "这一轮干完，随任务休眠")
  }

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
      try? await recorder.update(sessionID: "x", state: .thinking, turnStartedAt: .now, turnOpener: TurnOpener(delivery: request.id, cue: false))
      try? await recorder.update(sessionID: "x", state: .settled)
      return .succeeded
    }
    try await executor.start()
    let sent = try await store.requestDelivery(mode == .command ? "/review" : "再跑一遍测试", to: target("x"), on: "mac", mode: mode)
    _ = try await eventually(store, { try $0.deliveryRequest(sent.id)?.status }) { $0 == .known(.succeeded) }
    await executor.stop()

    try await store.setStatus(task.id, .done)
    #expect(try await ends("x").count == 1, "这一轮已经跑完、事也做完了：该随任务休眠，却按'刚送到还没开工'一直等")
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

  @Test func Cue把做完的事的会话留给他回_重开那件事() async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("修登录")
    try await recorder.update(sessionID: "x", state: .settled, title: "修登录", hosted: true)
    try await store.bindSession("x", to: task.id)
    try await store.setStatus(task.id, .done)
    try await store.leaveToYou("x")
    #expect(try await store.card(task.id)?.status == .inProgress, "留给他回就是要他看：那件事没做完")
    #expect(try await ends("x").isEmpty, "正要的随任务休眠作罢")
  }

  @Test func 不是这台Mac的会话_手机上收尾任务不请休眠() async throws {
    let phone = try Fixture(host: nil)
    let recorder = try await phone.store.runtimeRecorder(on: "mac")
    let task = try await phone.store.createTask("修登录")
    try await recorder.update(sessionID: "x", state: .settled, title: "修登录", hosted: true)
    try await phone.store.bindSession("x", to: task.id)
    try await phone.store.setStatus(task.id, .done)
    #expect(try await phone.store.deliveryRequests(toSession: "x").isEmpty, "休眠只由宿主判，别的设备只改卡")
  }
}
