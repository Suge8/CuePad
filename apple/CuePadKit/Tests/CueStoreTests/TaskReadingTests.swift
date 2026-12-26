import CueStore
import CueTestSupport
import Foundation
import Testing

/// 会话欠不欠一次「任务改了」的提醒（`CueStore.claimTaskChange`）：欠着的不能丢，也不能提醒两次。
@Suite struct TaskReadingTests {
  let clock = ManualTiming()
  let fixture: Fixture
  var store: CueStore { fixture.store }
  init() throws { fixture = try Fixture(timing: clock.timing) }

  func setup() async throws -> UUID {
    _ = try await store.recordMacPresence(host: "mac", bootID: TestBoot.id) { true }
    let id = try await store.createTask("修登录\n按钮蓝色").id
    try await StateRecorder(store: store, hostID: "mac", timing: clock.timing, bootID: TestBoot.id).update(sessionID: "x", state: .settled, title: "x", hosted: true)
    try await store.bindSession("x", to: id)
    try await edit(id, "按钮绿色")
    return id
  }

  func edit(_ id: UUID, _ rest: String) async throws {
    try await store.updateCard(id) { $0.rest = rest }
    clock.advance(.seconds(6))
  }

  @Test func 带着新正文的那句被拒收_仍欠着() async throws {
    let id = try await setup()
    let req = try await store.speak("修登录\n按钮绿色", to: "x", host: "mac")
    let claimed = try await store.claimTaskChange(of: "x", saying: req)
    try await store.returnTaskChange(claimed)
    let again = try await store.claimTaskChange(of: "x").cards
    #expect(again == [id])
  }

  @Test func 排队时删短了正文_仍提醒() async throws {
    let id = try await setup()
    let req = try await store.speak("修登录\n按钮绿色", to: "x", host: "mac")
    try await store.updateCard(id) { $0.rest = nil }
    clock.advance(.seconds(6))
    #expect(try await store.claimTaskChange(of: "x", saying: req).cards == [id])
  }

  @Test func 旧提醒迟到的失败_不再提醒一次() async throws {
    let id = try await setup()
    let old = try await store.claimTaskChange(of: "x")
    try await store.noteRead(try #require(try await store.card(id)), by: "x")
    try await edit(id, "按钮紫色")
    let req = try await store.speak("继续", to: "x", host: "mac")
    #expect(try await store.claimTaskChange(of: "x", saying: req).cards == [id])
    try await store.returnTaskChange(old)
    let again = try await store.claimTaskChange(of: "x").cards
    #expect(again.isEmpty)
  }

  @Test func 开会话的工夫删短了正文_仍提醒() async throws {
    let id = try await setup()
    try await store.recordMacAgents(host: "mac", name: "mac", [MacAgent(kind: .pi, model: nil, models: [])], problems: [])
    let start = try await store.startLeaf(id, fresh: true, host: "mac")
    #expect(start.launch?.prompt?.contains("按钮绿色") == true)
    try await store.updateCard(id) { $0.rest = nil }
    clock.advance(.seconds(6))
    try await StateRecorder(store: store, hostID: "mac", timing: clock.timing, bootID: TestBoot.id).update(sessionID: "y", state: .thinking, title: "y", launchToken: try #require(start.launch?.token), hosted: true)
    #expect(try await store.card(id)?.piSessionID == "y")
    let again = try await store.claimTaskChange(of: "y").cards
    #expect(again == [id])
  }

  @Test func 接着旧会话做下一步_排队时改了_提醒() async throws {
    _ = try await store.recordMacPresence(host: "mac", bootID: TestBoot.id) { true }
    let top = try await store.createTask("发布").id
    let first = try await store.createTask("调研", under: top).id
    let second = try await store.createTask("脚本\n部署测试环境", under: top).id
    try await StateRecorder(store: store, hostID: "mac", timing: clock.timing, bootID: TestBoot.id).update(sessionID: "x", state: .settled, title: "x", hosted: true)
    try await store.bindSession("x", to: first)
    try await store.setStatus(first, .done)
    let req = try await store.startLeaf(second, host: "mac")
    try await edit(second, "仅检查，别部署")
    #expect(req.target.ref == "x" && req.content.contains("部署测试环境"))
    let changed = try await store.claimTaskChange(of: "x", saying: req).cards
    try await store.linkDeliveredCard(req, toSession: "x")
    #expect(try await store.card(second)?.piSessionID == "x")
    let after = try await store.claimTaskChange(of: "x").cards
    #expect(changed + after == [second])
  }

  @Test func 空着的一步没有可读的_不提醒() async throws {
    _ = try await store.recordMacPresence(host: "mac", bootID: TestBoot.id) { true }
    try await store.recordMacAgents(host: "mac", name: "mac", [MacAgent(kind: .pi, model: nil, models: [])], problems: [])
    let top = try await store.createTask("发布").id
    let id = try await store.createTask("调研", under: top).id
    try await store.updateCard(id) { $0.body = "" }
    let start = try await store.startLeaf(id, host: "mac")
    try await StateRecorder(store: store, hostID: "mac", timing: clock.timing, bootID: TestBoot.id).update(sessionID: "x", state: .thinking, title: "x", launchToken: try #require(start.launch?.token), hosted: true)
    clock.advance(.seconds(6))
    let changed = try await store.claimTaskChange(of: "x", saying: start).cards
    #expect(changed.isEmpty)
  }

  @Test func 开场那句被拒收_会话什么都没收到_下一句带上() async throws {
    let id = try await setup()
    try await store.recordMacAgents(host: "mac", name: "mac", [MacAgent(kind: .pi, model: nil, models: [])], problems: [])
    let start = try await store.startLeaf(id, fresh: true, host: "mac")
    try await StateRecorder(store: store, hostID: "mac", timing: clock.timing, bootID: TestBoot.id)
      .update(sessionID: "y", state: .settled, title: "y", launchToken: try #require(start.launch?.token), hosted: true)
    let opening = try await store.claimTaskChange(of: "y", saying: start)
    #expect(opening.cards.isEmpty, "开场就是此刻的内容")
    try await store.returnTaskChange(opening)
    #expect(try await store.claimTaskChange(of: "y").cards == [id])
  }

  @Test func 直接说了新正文_不提醒_之后又改才提醒() async throws {
    let id = try await setup()
    let said = try await store.speak("修登录\n按钮绿色", to: "x", host: "mac")
    #expect(try await store.claimTaskChange(of: "x", saying: said).cards.isEmpty)
    try await edit(id, "按钮紫色")
    #expect(try await store.claimTaskChange(of: "x").cards == [id])
  }

  /// 一条空着的会话，和交给它、另加了一句的一件任务
  private func handedWithWords() async throws -> (UUID, DeliveryRequest) {
    _ = try await store.recordMacPresence(host: "mac", bootID: TestBoot.id) { true }
    try await StateRecorder(store: store, hostID: "mac", timing: clock.timing, bootID: TestBoot.id).update(sessionID: "x", state: .settled, title: "x", hosted: true)
    let id = try await store.createTask("写发布说明\n列出改动").id
    return (id, try await store.speak("写发布说明\n列出改动\n\n先别发出去", to: "x", card: id, host: "mac"))
  }

  @Test func 交给已有会话时另加了几句_排队时只挪了位置_不提醒() async throws {
    let (id, said) = try await handedWithWords()
    let other = try await store.createTask("别的")
    clock.advance(.seconds(2))
    try await store.moveCard(id, to: .top(project: other.projectID), after: other.id)
    clock.advance(.seconds(6))
    #expect(try await store.claimTaskChange(of: "x", saying: said).cards.isEmpty)
  }

  @Test func 交给已有会话时另加了几句_紧接着改了内容_提醒() async throws {
    let (id, said) = try await handedWithWords()
    try await edit(id, "仅列出已公开的改动")
    #expect(try await store.claimTaskChange(of: "x", saying: said).cards == [id])
  }

  @Test func 没送到之后改了内容_重发的还是旧话_提醒() async throws {
    let (id, said) = try await handedWithWords()
    try await edit(id, "仅列出已公开的改动")
    try await store.deleteDelivery(said.id)
    let again = try await store.speak(said.content, to: "x", card: id, host: "mac")
    #expect(try await store.claimTaskChange(of: "x", saying: again).cards == [id])
  }

  @Test func 旧版本发来的请求不带交的是哪一版_排队时改了内容_提醒() async throws {
    let (id, said) = try await handedWithWords()
    try RawDB(fixture.url).exec("UPDATE deliveryRequests SET sessionBindingRevision = json_remove(sessionBindingRevision, '$.handed')")
    try await edit(id, "仅列出已公开的改动")
    let old = try #require(try await store.deliveryRequest(said.id))
    #expect(try await store.claimTaskChange(of: "x", saying: old).cards == [id])
  }

  @Test func 交任务的那句被拒收_再对它说别的_内容它还没收到_提醒() async throws {
    let (id, said) = try await handedWithWords()
    try await store.returnTaskChange(try await store.claimTaskChange(of: "x", saying: said))
    try await store.deleteDelivery(said.id)
    let other = try await store.speak("去做这件", to: "x", card: id, host: "mac")
    #expect(try await store.claimTaskChange(of: "x", saying: other).cards == [id])
  }

  @Test func 排着队的旧话送到时_它已读过更新的_不提醒_之后又改才提醒() async throws {
    let id = try await setup()
    let said = try await store.speak("修登录\n按钮绿色\n\n顺便看看布局", to: "x", card: id, host: "mac")
    try await edit(id, "按钮紫色")
    try await store.noteRead(try #require(try await store.card(id)), by: "x")
    #expect(try await store.claimTaskChange(of: "x", saying: said).cards.isEmpty)
    try await edit(id, "按钮黑色")
    #expect(try await store.claimTaskChange(of: "x").cards == [id])
  }
}
