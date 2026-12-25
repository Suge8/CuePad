import CueStore
import CueTestSupport
import Foundation
import Testing

/// 正在做的任务改了正文，会话不知道（`CueStore.untold`）：卡上写「改动还没告诉 Agent」。
@Suite struct HandedTests {
  let clock = ManualTiming()
  let fixture: Fixture
  var store: CueStore { fixture.store }

  init() throws { fixture = try Fixture(timing: clock.timing) }

  /// 会话 x 在做的一件，正文是「按钮蓝色」，之后他改成「按钮绿色」。
  private func edited() async throws -> UUID {
    _ = try await store.recordMacPresence(host: "mac", bootID: TestBoot.id) { true }
    let task = try await store.createTask("修登录\n按钮蓝色").id
    try await StateRecorder(store: store, hostID: "mac", timing: clock.timing, bootID: TestBoot.id)
      .update(sessionID: "x", state: .settled, title: "x", hosted: true)
    try await store.bindSession("x", to: task)
    #expect(try await !untold(task))
    try await rewrite(task, "按钮绿色")
    #expect(try await untold(task))
    return task
  }

  private func untold(_ task: UUID) async throws -> Bool { try await store.untold(try #require(try await store.card(task))) }

  private func rewrite(_ task: UUID, _ rest: String?) async throws {
    clock.advance(.seconds(1))
    try await store.updateCard(task) { $0.rest = rest }
  }

  /// 点「发送」：把整段正文说给会话。
  private func tell(_ task: UUID) async throws -> DeliveryRequest {
    clock.advance(.seconds(1))
    let sent = try await store.speak("以这一版为准：\n\n" + (try #require(try await store.card(task))).handout, to: "x", card: task, host: "mac")
    #expect(try await !untold(task), "正在路上")
    return sent
  }

  private func finish(_ request: DeliveryRequest, _ outcome: DeliveryOutcome) async throws {
    clock.advance(.seconds(1))
    let executor = DeliveryExecutor(store: store, hostID: "mac", timing: clock.timing, onIssue: { Issue.record("\($0)") }) { _, _ in outcome }
    try await executor.start()
    try await eventually("有了结果") { try await store.deliveryRequest(request.id)?.isOpen != true }
    await executor.stop()
  }

  @Test func 告诉了才收起_没送到和撤回了仍提醒() async throws {
    let task = try await edited()
    let failed = try await tell(task)
    try await finish(failed, .failed(ShownText("断开")))
    #expect(try await untold(task))
    #expect(try await store.withdrawFailedDelivery(failed.id))
    #expect(try await untold(task), "划掉没送到的那句")

    #expect(try await store.withdrawDelivery(try await tell(task).id, locallyOn: "mac"))
    #expect(try await untold(task), "撤回")

    try await finish(try await tell(task), .succeeded)
    #expect(try await !untold(task))
  }

  /// 他说出去的是按下那一刻的正文：送到之前又改的，删短了、改回最初的，都仍没告诉。
  @Test(arguments: [nil, "按钮蓝色", "按钮红色"]) func 送到之前又改了_仍提醒(rest: String?) async throws {
    let task = try await edited()
    try await rewrite(task, "按钮蓝色\n再加深色版")
    let sent = try await tell(task)
    try await rewrite(task, rest)
    try await finish(sent, .succeeded)
    #expect(try await untold(task))
    try await rewrite(task, "按钮蓝色\n再加深色版")
    #expect(try await !untold(task), "改回说出去的那一版")
  }

  /// 它落进了会话。
  private func lands(_ request: DeliveryRequest, in session: String = "x") async throws {
    clock.advance(.seconds(1))
    let said = ChatMessage(sessionID: session, entryID: "said", seq: 1, role: .user, text: "改了", at: clock.now, deliveryID: request.id)
    try await store.writeTranscript(SessionTranscript(sessionID: session, messages: [said], recap: Recap(lastPrompt: "改了")))
  }

  /// 说过的话过几天就清掉请求：送到了的不再提醒，没送到的照旧。
  @Test(arguments: [true, false]) func 请求清掉之后(heard: Bool) async throws {
    let task = try await edited()
    let sent = try await tell(task)
    if heard { try await lands(sent) } else { try await finish(sent, .unconfirmed(ShownText("没等到"))) }
    clock.advance(.seconds(8 * 86_400))
    try await store.deleteExpiredDeliveries(host: "mac")
    #expect(try await store.deliveryRequest(sent.id) == nil, "前提：清掉了")
    #expect(try await untold(task) == !heard)
  }

  /// 没带话直接开的会话（任务和这一步都空着时，拼出来的开场只有换行），之后他才把要做的事写在卡上：会话不知道。
  @Test(arguments: [nil, "\n\n"]) func 空着开的会话_后来写了正文_提醒(prompt: String?) async throws {
    _ = try await store.recordMacPresence(host: "mac", bootID: TestBoot.id) { true }
    let launch = try await store.requestLaunch(LaunchRequest(project: Project.defaultID, prompt: prompt, token: "t"), title: "", on: "mac")
    try await finish(launch, .succeeded)
    try await StateRecorder(store: store, hostID: "mac", timing: clock.timing, bootID: TestBoot.id)
      .update(sessionID: "y", state: .settled, title: "y", launchToken: "t", hosted: true)
    clock.advance(.seconds(8 * 86_400))
    try await store.deleteExpiredDeliveries(host: "mac")
    #expect(try await store.deliveryRequest(launch.id) == nil, "前提：清掉了")
    let task = try #require(launch.cardID)
    try await store.updateCard(task) { $0.body = "修登录" }
    #expect(try await !untold(task), "只起了名字")
    try await rewrite(task, "按钮绿色")
    #expect(try await untold(task))
  }

  /// 会话开出来了不等于开场那句送进去了（Agent 没登录就不收），在会话里认出它才收起。
  @Test(arguments: [true, false]) func 另开新会话没确认_听到了才收起(heard: Bool) async throws {
    let task = try await edited()
    try await store.recordMacAgents(host: "mac", name: "mac", [MacAgent(kind: .claudeCode, model: nil, models: [])], problems: [])
    let start = try await store.startLeaf(task, fresh: true, host: "mac", cue: true)
    try await finish(start, .unconfirmed(Speech.unconfirmedReason))
    try await StateRecorder(store: store, hostID: "mac", timing: clock.timing, bootID: TestBoot.id)
      .update(sessionID: "y", state: .settled, title: "y", launchToken: try #require(start.launch?.token), hosted: true)
    #expect(try await store.card(task)?.piSessionID == "y", "前提：开出来了")
    if heard { try await lands(start, in: "y") }
    #expect(try await untold(task) == !heard)
  }

  /// 旧会话还挂着，给这件另开新会话没开成：旧会话没听过改动。
  @Test func 另开新会话没开成_仍提醒() async throws {
    let task = try await edited()
    try await store.recordMacAgents(host: "mac", name: "mac", [MacAgent(kind: .claudeCode, model: nil, models: [])], problems: [])
    let start = try await store.startLeaf(task, fresh: true, host: "mac", cue: true)
    #expect(try await !untold(task))
    try await finish(start, .failed(ShownText("起不来")))
    #expect(try await untold(task))
  }

  /// 他把正文清空，再空着另开一个，没开成：旧会话还照原来的正文做。
  @Test func 清空正文后空着另开没开成_仍提醒() async throws {
    let task = try await edited()
    try await store.updateCard(task) { $0.body = "" }
    try await store.recordMacAgents(host: "mac", name: "mac", [MacAgent(kind: .claudeCode, model: nil, models: [])], problems: [])
    try await finish(try await store.startLeaf(task, fresh: true, host: "mac"), .failed(ShownText("起不来")))
    #expect(try await untold(task))
  }
}
