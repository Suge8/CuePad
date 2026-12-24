import CueStore
import Foundation
import Testing

/// Cue 开下一步（`startLeaf`）：同一件任务还有会话没停下就不开，真停下了就开得了。
@Suite struct NextStepTests {
  let fixture = try! Fixture()
  var store: CueStore { fixture.store }

  private func steps() async throws -> (recorder: StateRecorder, project: UUID, top: UUID, first: UUID, second: UUID) {
    let recorder = try await store.runtimeRecorder(on: "mac")
    try await store.recordMacAgents(host: "mac", name: nil, [MacAgent(kind: .pi, model: nil, models: [])])
    let project = try await store.createProject(name: "演示", color: "blue").id
    let top = try await store.createTask("发布", in: project).id
    let first = try await store.createTask("调研", under: top).id, second = try await store.createTask("改脚本", under: top).id
    return (recorder, project, top, first, second)
  }

  private func run(_ handler: @escaping @Sendable (DeliveryRequest) async -> DeliveryOutcome, _ body: () async throws -> Void) async throws {
    let executor = DeliveryExecutor(store: store, hostID: "mac", onIssue: { Issue.record("\($0)") }) { request, _ in await handler(request) }
    try await executor.start()
    try await body()
    await executor.stop()
  }

  /// 做完的一步，会话后来绑去做另一件任务，在跑 / 在问他。
  @Test(arguments: [WorkState.thinking, .waitingForUser])
  func 做完那步的会话去做别的任务_下一步开得了(state: WorkState) async throws {
    let (recorder, project, _, first, second) = try await steps()
    try await recorder.update(sessionID: "x", state: .settled, title: "x", projectID: project, hosted: true)
    try await store.bindSession("x", to: first)
    try await store.setStatus(first, .done)
    let other = try await store.createTask("另一件", in: project)
    try await store.bindSession("x", to: other.id)
    try await recorder.update(
      sessionID: "x", state: state, question: state == .waitingForUser ? Question(promptID: "p", kind: .confirm, text: "继续？") : nil)
    let next = try await store.startLeaf(second, fresh: true, host: "mac", cue: true)
    #expect(next.mode == .known(.start))
  }

  /// 对这一步说的话结果未确认，会话早已歇下、这一步已做完。
  @Test func 说的话未确认_会话歇下且做完_下一步开得了() async throws {
    let (recorder, project, _, first, second) = try await steps()
    try await recorder.update(sessionID: "x", state: .settled, title: "x", projectID: project, hosted: true)
    try await store.bindSession("x", to: first)
    try await run({ _ in .unconfirmed(DeliveryRequest.interruptedReason) }) {
      let said = try await store.speak("补一条证据", to: "x", card: first, host: "mac", cue: true).id
      _ = try await eventually(store, { try $0.deliveryRequest(said)?.status }) { $0 == .known(.unconfirmed) }
    }
    await nextMillisecond()
    try await recorder.update(sessionID: "x", state: .thinking)
    try await recorder.update(sessionID: "x", state: .settled)
    try await store.setStatus(first, .done)
    try await store.deleteExpiredDeliveries(at: .now.addingTimeInterval(6 * 86_400), host: "mac")
    let next = try await store.startLeaf(second, host: "mac", cue: true)
    #expect(next.target.ref == "x")
  }

  /// 会话进程已上桥（歇着）、开场白还没送进去：Mac 还在办上一步的开工。
  @Test func 会话刚上桥开场白没送_下一步不开() async throws {
    let (recorder, project, _, first, second) = try await steps()
    try await run({ [store] request in
      guard let launch = request.launch else { return .succeeded }
      do {
        try await recorder.update(sessionID: "x", state: .settled, title: "x", projectID: project, launchToken: launch.token, hosted: true)
        let status = try await store.deliveryRequest(request.id)?.status
        #expect(status == .known(.executing))
        await #expect(throws: CueStoreError.stepInHand("调研")) { try await store.startLeaf(second, host: "mac", cue: true) }
      } catch { Issue.record(error) }
      return .succeeded
    }) {
      let launch = try await store.startLeaf(first, host: "mac", cue: true).id
      _ = try await eventually(store, { try $0.deliveryRequest(launch)?.status }) { $0 == .known(.succeeded) }
    }
  }

  /// 上一步被打断或已休眠，有人对它的会话说了"继续"（不带卡），还在叫醒它。
  @Test(arguments: [WorkState.interrupted, .ended], [true, false])
  func 正叫醒停下的上一步_下一步不开(state: WorkState, cue: Bool) async throws {
    let (recorder, project, _, first, second) = try await steps()
    try await recorder.update(sessionID: "x", state: .settled, title: "x", projectID: project, hosted: true)
    try await store.bindSession("x", to: first)
    try await recorder.update(sessionID: "x", state: .thinking)
    if state == .ended { try await recorder.end(sessionID: "x") } else { try await recorder.exited(sessionID: "x", spoke: true) }
    let said = try await store.speak("从中断的地方继续", to: "x", host: "mac", cue: cue)
    #expect(said.cardID == nil && said.isOpen)
    for fresh in [false, true] {
      await #expect(throws: CueStoreError.stepInHand("调研")) { try await store.startLeaf(second, fresh: fresh, host: "mac", cue: true) }
    }
  }

  /// 话（或开场白）送到了，这一轮还没开始进程就没了：记成被打断，不是歇着；下一步开得了。
  @Test(arguments: ["说的话", "开场白"], ["退出", "CuePad 重开"])
  func 话送到后没开工进程就没了_记成被打断(what: String, how: String) async throws {
    let (recorder, project, _, first, second) = try await steps()
    @Sendable func up(_ token: String? = nil) async throws {
      var snapshot = SessionSnapshot(sessionID: "x", state: .settled, times: SessionTimes(stateSince: .now, busySince: nil))
      (snapshot.title, snapshot.projectID, snapshot.launchToken, snapshot.hosted) = ("x", project, token, true)
      snapshot.process = SessionProcess(pid: 1, startedAt: 1)
      try await recorder.update(snapshot)
    }
    if what == "说的话" {
      try await up()
      try await store.bindSession("x", to: first)
    }
    try await run({ request in
      if let token = request.launch?.token { do { try await up(token) } catch { Issue.record(error) } }
      return .succeeded
    }) {
      let sent = what == "说的话"
        ? try await store.speak("补一条证据", to: "x", card: first, host: "mac", cue: true).id : try await store.startLeaf(first, host: "mac", cue: true).id
      _ = try await eventually(store, { try $0.deliveryRequest(sent)?.status }) { $0 == .known(.succeeded) }
    }
    await #expect(throws: CueStoreError.stepInHand("调研"), "刚送到，马上要开工") { try await store.startLeaf(second, host: "mac", cue: true) }
    await nextMillisecond()
    if how == "退出" { try await recorder.exited(sessionID: "x", spoke: true) } else { _ = try store.launchMac(host: "mac", bootID: TestBoot.id) { _ in false } }
    #expect(try await store.sessionState("x")?.state == .known(.interrupted))
    let next = try await store.startLeaf(second, host: "mac", cue: true)
    #expect(next.target.ref == "x")
  }

  /// 送达记在进程没了之后（交出去还没记下，进程先退了）：同样记成被打断，下一步开得了。
  @Test func 进程先没了才记下送达_下一步开得了() async throws {
    let (recorder, project, _, first, second) = try await steps()
    try await recorder.update(sessionID: "x", state: .settled, title: "x", projectID: project, hosted: true)
    try await store.bindSession("x", to: first)
    try await run({ _ in
      do { try await recorder.exited(sessionID: "x", spoke: true) } catch { Issue.record(error) }
      return .succeeded
    }) {
      await nextMillisecond()
      let sent = try await store.speak("补一条证据", to: "x", card: first, host: "mac", cue: true).id
      _ = try await eventually(store, { try $0.deliveryRequest(sent)?.status }) { $0 == .known(.succeeded) }
    }
    #expect(try await store.sessionState("x")?.state == .known(.interrupted))
    #expect(try await store.startLeaf(second, host: "mac", cue: true).target.ref == "x")
  }

  /// 定时到点（`fresh`）碰上自己上一次还没停：不另开，报的是它；停下后开得了。有没有子任务都一样。
  @Test(arguments: [false, true], [WorkState.thinking, .waitingForUser])
  func 上一次还没停下_这一次不另开(stepped: Bool, state: WorkState) async throws {
    let (recorder, project, top, first, _) = try await steps()
    let single = try await store.createTask("看看竞品更新", in: project).id
    let task = stepped ? top : single, leaf = stepped ? first : single, name = stepped ? "调研" : "看看竞品更新"
    try await recorder.update(sessionID: "x", state: .settled, title: "x", projectID: project, hosted: true)
    try await store.bindSession("x", to: leaf)
    try await recorder.update(sessionID: "x", state: state, question: state == .waitingForUser ? Question(promptID: "p", kind: .confirm, text: "继续？") : nil)
    await #expect(throws: CueStoreError.stepInHand(name)) { try await store.startLeaf(task, fresh: true, host: "mac", cue: true) }
    #expect(try await store.deliveryRequests().filter { $0.mode == .known(.start) }.isEmpty)
    try await recorder.update(sessionID: "x", state: .settled)
    #expect(try await store.startLeaf(task, fresh: true, host: "mac", cue: true).mode == .known(.start))
  }
}
