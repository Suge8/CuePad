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
