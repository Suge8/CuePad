@testable import CueStore
import Foundation
import Testing

/// 叫来帮忙的停下、出错、问他时该到谁那里（审查 12-25）：不报给 Cue；归他的不漏，他叫停的不再打扰他。
@Suite struct HelperStopTests {
  let clock = ManualTiming()
  let fixture: Fixture
  var store: CueStore { fixture.store }
  let recorder: StateRecorder

  init() throws {
    fixture = try Fixture(timing: clock.timing)
    recorder = StateRecorder(store: fixture.store, hostID: "mac", timing: clock.timing, bootID: TestBoot.id)
  }

  private func target(_ id: String) -> SendTarget { SendTarget(kind: .piSession, name: id, ref: id) }

  private func helper(_ state: WorkState, by call: DeliveryRequest) async throws {
    clock.advance(.seconds(1))
    try await recorder.update(
      sessionID: "helper", state: state, title: "helper", turnStartedAt: state == .thinking ? clock.now : nil,
      turnOpener: TurnOpener(delivery: call.id, cue: false), launchToken: call.launch?.token, hosted: true, agent: .codex)
  }

  private func helperAsks() async throws {
    try await recorder.update(sessionID: "helper", state: .waitingForUser, question: Question(promptID: "p", kind: .confirm, text: "允许吗？"))
  }

  /// Cue 在值班；caller 挂着一件事，照他的点名叫来了 helper，helper 正在做。
  private func called() async throws -> (task: UUID, said: UUID, call: DeliveryRequest) {
    _ = try await store.recordMacPresence(host: "mac", bootID: TestBoot.id) { true }
    _ = try await store.updateCueProfile { [clock] in ($0.hostID, $0.enabledAt) = ("mac", clock.now) }
    let project = try await store.createProject(name: "Work", color: "blue").id
    try await store.recordMacAgents(host: "mac", name: nil, [MacAgent(kind: .codex, model: nil, models: [])])
    let task = try await store.createTask("退款", in: project).id
    try await recorder.update(sessionID: "caller", state: .settled, title: "caller", projectID: project, hosted: true, agent: .claudeCode)
    try await store.bindSession("caller", to: task)
    let said = try await store.requestDelivery("改完让 @Codex 看", to: target("caller"), on: "mac")
    try await store.seedLanded([said.id])
    clock.advance(.seconds(1))
    try await recorder.update(sessionID: "caller", state: .thinking, turnStartedAt: clock.now, turnOpener: TurnOpener(delivery: said.id, cue: false))
    let call = try await calls("看看", said.id)
    #expect(try await store.sessionState("helper")?.calledBy == "caller", "前提")
    return (task, said.id, call)
  }

  private func calls(_ text: String, _ ticket: UUID) async throws -> DeliveryRequest {
    let call = try await store.call(.codex, saying: text, ticket: ticket)
    try await store.seedLanded([call.id])
    try await helper(.thinking, by: call)
    return call
  }

  /// 这台 Mac 办请求；`handle` 是办的时候做的事（`MacExecutor`）。
  private func mac(_ handle: @escaping @Sendable (DeliveryRequest) async throws -> Void) async throws -> DeliveryExecutor {
    let executor = DeliveryExecutor(store: store, hostID: "mac", timing: clock.timing, onIssue: { Issue.record("\($0)") }) { request, _ in
      do { try await handle(request) } catch { Issue.record(error) }
      return .succeeded
    }
    try await executor.start()
    return executor
  }

  private func hisStop(of session: String, _ meanwhile: @escaping @Sendable () async throws -> Void) async throws {
    let stop = try await store.requestStop(of: target(session), on: "mac").id
    let mac = try await mac { _ in try await meanwhile() }
    try await eventually("停止请求办完") { try await store.deliveryRequest(stop)?.isOpen != true }
    await mac.stop()
  }

  private func pushed() async throws -> Bool {
    let stopped = try #require(try await store.sessionState("helper"))
    #expect(try await store.cueAssignment().leftToYou(stopped), "停在他手里")
    return try await store.flagLeftToYou(CueLeft(stopOf: stopped), host: "mac") != nil
  }

  @Test func 停过帮手一次_再叫它来出了错_照样提醒他() async throws {
    let (_, said, first) = try await called()
    try await hisStop(of: "helper") { [store] in try await store.cutCalls(to: "helper") }
    try await helper(.settled, by: first)
    try await helper(.error, by: try await calls("再看看", said))
    #expect(try await pushed())
  }

  @Test func 停下叫人的那条_帮手的后台活随后断了_不推给他() async throws {
    let (_, _, call) = try await called()
    try await hisStop(of: "caller") { [store] in _ = try await store.cutCalls(by: "caller") }
    try await recorder.update(sessionID: "caller", state: .settled)
    try await helper(.delegating, by: call)
    clock.advance(.seconds(1))
    try await recorder.exited(sessionID: "helper", spoke: true)
    #expect(try await store.sessionState("helper")?.state == .known(.interrupted), "前提")
    #expect(try await !pushed())
  }

  /// 旧版手机把帮手当普通会话，能替它选档，随同步过来。
  @Test(arguments: [WorkState.waitingForUser, .error]) func 帮手被选成Cue全权_问他或出错仍到他那里(stop: WorkState) async throws {
    let (_, _, call) = try await called()
    try await store.receive(.tier("helper", .full), at: clock.now)
    if stop == .waitingForUser { try await helperAsks() } else { try await helper(stop, by: call) }
    #expect(try await !store.cueChanges(after: CueMarks(0)).changes.contains { $0.session?.sessionID == "helper" }, "帮手的事不报给 Cue")
    let yours = stop == .waitingForUser
      ? try await store.cueWaiting().map(\.session.sessionID) : try await store.sessionsAwaitingReply().map(\.sessionID)
    #expect(yours.contains("helper"))
  }

  @Test func 帮手随任务起了同一个名字_按名字找到的是做这件事的那条() async throws {
    _ = try await called()
    for id in ["caller", "helper"] { try await recorder.update(sessionID: id, state: .thinking, title: "退款") }
    #expect(try await store.sessions(matching: "退款").map(\.sessionID) == ["caller"])
  }

  @Test func 帮手不单独交给Cue() async throws {
    _ = try await called()
    await #expect(throws: CueStoreError.self) { try await store.setTier(.full, of: "helper") }
  }

  @Test func 叫人的那条已歇下_帮手还在问他_删任务先问一句_删了那一问也收掉() async throws {
    let (task, _, _) = try await called()
    try await helperAsks()
    try await recorder.update(sessionID: "caller", state: .settled)
    #expect(try await store.sessionsLosing(toTrash: [task]).map(\.sessionID) == ["caller"])
    _ = try store.launchMac(host: "mac", bootID: TestBoot.id) { _ in true }
    _ = try await store.trashCards([task])
    try await recorder.end(sessionID: "caller", confirming: [])
    #expect(try await store.cueWaiting().isEmpty)
  }

  @Test func 它们的Mac睡着时他把那件点完成_帮手在问的也不再等他() async throws {
    let (task, _, _) = try await called()
    try await helperAsks()
    try await recorder.update(sessionID: "caller", state: .settled)
    try await store.recordMacPresence(host: "mac") { false }
    let phone = try CueStore(location: .isolated(fixture.directory), timing: clock.timing, host: nil)
    #expect(try await phone.cueWaiting().map(\.session.sessionID) == ["helper"])
    try await phone.setStatus(task, .done)
    #expect(try await phone.cueWaiting().isEmpty)
    let row = try #require(try await phone.sessionItems(sessionIDs: ["helper"])["helper"])
    #expect(SessionShown(row.state, cue: .off).status != .asking, "那一行也不再写等你")
  }

  @Test func 都休眠之后他直接追问帮手_帮手问他时照旧等他() async throws {
    let (task, _, call) = try await called()
    try await helper(.settled, by: call)
    try await recorder.update(sessionID: "caller", state: .settled)
    _ = try store.launchMac(host: "mac", bootID: TestBoot.id) { _ in true }
    let mac = try await mac { [recorder] request in
      guard request.mode == .known(.end), let session = request.target.ref else { return }
      try await recorder.end(sessionID: session, confirming: request.coveredEndRequests)
    }
    _ = try await store.trashCards([task])
    for id in ["caller", "helper"] { try await eventually("\(id) 休眠") { try await store.sessionState(id)?.state == .known(.ended) } }
    clock.advance(.seconds(1))
    let said = try await store.speak("第二处再讲讲", to: "helper", host: "mac")
    try await eventually("送到") { try await store.deliveryRequest(said.id)?.status == .known(.succeeded) }
    try await helper(.thinking, by: said)
    clock.advance(.seconds(1))
    try await helperAsks()
    #expect(try await store.cueWaiting().map(\.session.sessionID) == ["helper"])
    await mac.stop()
  }
}

private extension CueStore {
  func receive(_ mark: Mark, at moment: Date) throws { try write { try putMark(mark, at: moment) } }
}
