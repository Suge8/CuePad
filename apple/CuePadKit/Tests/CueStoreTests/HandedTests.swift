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

  /// 旧会话还挂着，给这件另开新会话没开成：旧会话没听过改动。
  @Test func 另开新会话没开成_仍提醒() async throws {
    let task = try await edited()
    try await store.recordMacAgents(host: "mac", name: "mac", [MacAgent(kind: .claudeCode, model: nil, models: [])], problems: [])
    let start = try await store.startLeaf(task, fresh: true, host: "mac", cue: true)
    #expect(try await !untold(task))
    try await finish(start, .failed(ShownText("起不来")))
    #expect(try await untold(task))
  }
}
