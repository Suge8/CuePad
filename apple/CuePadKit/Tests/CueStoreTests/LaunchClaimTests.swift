@testable import CueStore
import Foundation
import Testing

@Suite struct LaunchClaimTests {
  let fixture = try! Fixture()
  var store: CueStore { fixture.store }

  @Test func 作废或被后来的交给盖过的开会话请求_不算正在开_开好时也不抢回() async throws {
    let project = try await store.createProject(name: "圆桌", color: "#111")
    try await store.setDirectory("/work", for: project.id)
    let bound = try await store.createTask("修乱序", in: project.id), handed = try await store.createTask("改文案", in: project.id)
    for (leaf, token) in [(bound, "t-bound"), (handed, "t-handed")] {
      _ = try await store.requestLaunch(LaunchRequest(project: project.id, prompt: nil, token: token), title: "圆桌", on: "mac-a", card: leaf.id)
    }
    #expect(try await store.launchingLeaves([bound.id, handed.id]) == [bound.id, handed.id])

    try await StateRecorder(store: store, hostID: "mac-a").update(sessionID: "s1", state: .settled, projectID: project.id)
    try await store.bindSession("s1", to: bound.id)
    try await store.unbindSession(from: bound.id)
    await nextMillisecond()
    _ = try await store.requestDelivery("先看看", to: SendTarget(kind: .piSession, name: "notes", ref: "s2"), on: "mac-a", card: handed.id)
    #expect(try await store.launchingLeaves([bound.id, handed.id]).isEmpty)

    try await StateRecorder(store: store, hostID: "mac-a").update(sessionID: "s-late", state: .thinking, title: "圆桌", launchToken: "t-handed")
    #expect(try await store.card(handed.id)?.piSessionID == nil)
    #expect(try await store.handedSessions()[handed.id] == .session("s2"))
  }

  /// 点开始之后、会话登记之前给这件加了一步：会话归那一步，同登记之后才加的；那一步已自己另开了的，不动它的。
  @Test(arguments: [false, true]) func 会话登记之前加了一步_开好时归那一步(started: Bool) async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("修登录")
    let launch = { [store] (card: UUID, token: String) in
      _ = try await store.requestLaunch(LaunchRequest(project: Project.defaultID, prompt: nil, token: token), title: token, on: "mac", card: card)
    }
    try await launch(task.id, "x")
    let step = try await store.createTask("先复现", under: task.id)
    if started { try await launch(step.id, "y") }
    for id in started ? ["x", "y"] : ["x"] { try await recorder.update(sessionID: id, state: .thinking, title: id, launchToken: id, hosted: true) }
    #expect(try await store.card(step.id)?.piSessionID == (started ? "y" : "x"))
    #expect(try await store.card(task.id)?.piSessionID == nil)
    if !started { #expect(try await store.tasks(.todo, .inProgress).flatMap(\.tasks).map(\.id) == [task.id, step.id], "多出一件空任务") }
  }

  /// 审查（12-26）：开工没成、划掉了的那件，拖成手上那一步，任务的会话照样接着做它，会话登记在拖之前之后都一样。
  @Test(arguments: [false, true]) func 开工没成划掉的_拖成手上那一步_会话归它(registered: Bool) async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let step = try await store.createTask("先复现"), task = try await store.createTask("修登录")
    let failed = try await store.requestLaunch(LaunchRequest(project: Project.defaultID, prompt: nil, token: "y"), title: "y", on: "mac", card: step.id)
    try await store.finishDelivery(failed, .failed(ShownText("启动失败")), at: .now)
    #expect(try await store.withdrawFailedDelivery(failed.id))
    _ = try await store.requestLaunch(LaunchRequest(project: Project.defaultID, prompt: nil, token: "x"), title: "x", on: "mac", card: task.id)
    let register = { _ = try await recorder.update(sessionID: "x", state: .thinking, title: "x", launchToken: "x", hosted: true) }
    if registered { try await register() }
    try await store.moveCard(step.id, to: .under(task.id), after: nil)
    if !registered { try await register() }
    #expect(try await [store.card(task.id)?.piSessionID, store.card(step.id)?.piSessionID] == [nil, "x"])
  }

  /// 审查（12-26）：手上那一步已有、或正另开自己的会话，任务这条会话就自成一件事：看得见，停下也不被请休眠，不管它从前做完过别的。
  @Test(arguments: [false, true]) func 拖来的那一步有自己的会话_任务这条自成一件事(registered: Bool) async throws {
    let (task, recorder) = try await working()
    let step = try await store.createTask("先复现")
    _ = try await store.requestLaunch(LaunchRequest(project: Project.defaultID, prompt: nil, token: "y"), title: "y", on: "mac", card: step.id)
    let register = { _ = try await recorder.update(sessionID: "y", state: .thinking, title: "y", launchToken: "y", hosted: true) }
    if registered { try await register() }
    try await store.moveCard(step.id, to: .under(task), after: nil)
    if !registered { try await register() }
    #expect(try await [store.card(task)?.piSessionID, store.card(step.id)?.piSessionID] == [nil, "y"])
    try await recorder.update(sessionID: "x", state: .waitingForUser, question: Question(promptID: "q", kind: .confirm, text: "先修哪个？"))
    #expect(try await store.tasks(.todo, .inProgress).flatMap(\.tasks).filter { $0.piSessionID == "x" }.count == 1)
    #expect(try await store.deliveryRequests(toSession: "x").allSatisfy { $0.mode != .known(.end) })
  }

  /// 审查（12-27）：带卡的话还在路上，给那件加了一步（会话随之交给它），又从那一步解了绑：话送到了也不再绑回来。
  @Test func 带卡的话还在路上_加了一步又解绑_送到后不绑回来() async throws {
    let (task, _) = try await working()
    let said = try await store.requestDelivery("接着做", to: SendTarget(kind: .piSession, name: "x", ref: "x"), on: "mac", card: task)
    let step = try await store.createTask("先复现", under: task)
    try await store.unbindSession(from: step.id)
    try await store.finishDelivery(said, .succeeded, at: .now)
    #expect(try await [store.card(task)?.piSessionID, store.card(step.id)?.piSessionID] == [nil, nil])
  }

  /// x 做完过一件，又在做第二件，其间把做完的那件归档了。
  private func working() async throws -> (task: UUID, StateRecorder) {
    let recorder = try await store.runtimeRecorder(on: "mac")
    try await recorder.update(sessionID: "x", state: .thinking, title: "x", hosted: true)
    let earlier = try await store.createTask("上一件"), task = try await store.createTask("修登录")
    try await store.bindSession("x", to: earlier.id)
    try await store.setStatus(earlier.id, .done)
    await nextMillisecond()
    try await store.bindSession("x", to: task.id)
    try await recorder.update(sessionID: "x", state: .thinking, turnStartedAt: .now)
    await nextMillisecond()
    _ = try await store.archive(earlier.id)
    await nextMillisecond()
    return (task.id, recorder)
  }

  @Test
  func 会话记录120秒后才到_开新会话的请求留着_仍能关联() async throws {
    let clock = ManualTiming()
    let project = try await store.createProject(name: "圆桌", color: "#111")
    let idea = try await store.createCard(in: project.id, body: "看一下重连")
    let executor = DeliveryExecutor(
      store: store, hostID: "mac-a", timing: clock.timing, onIssue: { Issue.record("\($0)") }
    ) { _, _ in .succeeded }
    try await executor.start()
    let launch = try await store.requestLaunch(
      LaunchRequest(project: project.id, prompt: nil, token: "t-late"), title: "圆桌", on: "mac-a", card: idea.id)
    let plain = try await store.requestDelivery("别的", to: SendTarget(kind: .piSession, name: "notes", ref: "s2"), on: "mac-a", mode: .quota)
    _ = try await eventually(store, { try $0.deliveryRequests().filter { $0.status == .known(.succeeded) }.count }) { $0 == 2 }

    try await clock.waitForSleeper(until: clock.now.addingTimeInterval(DeliveryExecutor.retention.seconds))
    clock.advance(DeliveryExecutor.retention * 2 + .seconds(1))
    _ = try await eventually(store, { try $0.deliveryRequest(plain.id) }) { $0 == nil }
    #expect(try await store.deliveryRequest(launch.id) != nil)
    #expect(try await store.handedSessions() == [idea.id: .launching(.pi)])

    try await StateRecorder(store: store, hostID: "mac-a").update(sessionID: "s-late", state: .thinking, title: "圆桌", launchToken: "t-late")
    #expect(try await store.card(idea.id)?.piSessionID == "s-late")

    try await clock.waitForSleeper()
    clock.advance(.seconds(DeliveryRequest.phaseLimit))
    _ = try await eventually(store, { try $0.deliveryRequest(launch.id) }) { $0 == nil }
    await executor.stop()
  }
}
