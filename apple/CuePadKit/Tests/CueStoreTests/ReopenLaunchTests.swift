import CueStore
import CueTestSupport
import Foundation
import Testing

/// 开会话没开成、或不知道开没开，再开一次（`requestLaunch` 的 `intent`）：说的是卡上此刻的正文，不是上一次请求里的；还没落到卡上的那句不丢。
@Suite struct ReopenLaunchTests {
  let clock = ManualTiming()
  let fixture: Fixture
  var store: CueStore { fixture.store }

  init() throws { fixture = try Fixture(timing: clock.timing) }

  private func open(_ said: String?, card: UUID? = nil, _ intent: SessionLaunchIntent = .new) async throws -> DeliveryRequest {
    clock.advance(.seconds(1))
    return try await store.requestLaunch(
      LaunchRequest(project: Project.defaultID, prompt: said, token: UUID().uuidString), title: "", on: "mac", card: card, intent: intent)
  }

  private func finish(_ request: DeliveryRequest, _ outcome: DeliveryOutcome) async throws {
    clock.advance(.seconds(1))
    let executor = DeliveryExecutor(store: store, hostID: "mac", timing: clock.timing, onIssue: { Issue.record("\($0)") }) { _, _ in outcome }
    try await executor.start()
    try await eventually("有了结果") { try await store.deliveryRequest(request.id)?.isOpen == false }
    await executor.stop()
  }

  private let failed = DeliveryOutcome.failed(ShownText("没登录"))

  /// 上一次怎么样了，再开时就是哪一种。
  enum Last: CaseIterable { case unsent, unconfirmed, failed }

  private func settle(_ request: DeliveryRequest, _ last: Last) async throws -> SessionLaunchIntent {
    switch last {
    case .unsent: return .replacing(request.id)
    case .unconfirmed:
      try await finish(request, .unconfirmed(ShownText("没等到")))
      return .repeatingConfirmed(request.id)
    case .failed:
      try await finish(request, failed)
      return .replacing(request.id)
    }
  }

  private func body(_ card: UUID?) async throws -> String? { try await store.card(try #require(card))?.body }

  @Test func 说的是上级_这一步_再加他补的() async throws {
    let top = try await store.createTask("登录改版\n先出稿").id, step = try await store.createTask("按钮蓝色", under: top).id
    #expect(try await open("先看日志", card: step).launch?.prompt == "登录改版\n先出稿\n\n按钮蓝色\n\n先看日志")
    #expect(try await open("\n", card: try await store.createCard(in: Project.defaultID, body: "看一下重连").id).launch?.prompt == "看一下重连")
  }

  @Test(arguments: Last.allCases) func 清空了正文再开_不说旧的(last: Last) async throws {
    let task = try await store.createTask("按钮蓝色").id
    let first = try await open(nil, card: task)
    #expect(first.launch?.prompt == "按钮蓝色")
    let again = try await settle(first, last)
    try await store.updateCard(task) { $0.body = "" }
    #expect(try await open(nil, card: task, again).launch?.prompt == nil)
  }

  @Test func 开的途中清空了正文_没开成也不写回旧的() async throws {
    let task = try await store.createTask("按钮蓝色").id
    let launch = try await open(nil, card: task)
    try await store.updateCard(task) { $0.body = "" }
    try await finish(launch, failed)
    #expect(try await store.card(task)?.status == .todo)
    #expect(try await body(task) == "")
  }

  /// 从输入框直接开的，没开成时那句话写到了任务上：之后它就是正文，清空了再开也不说。
  @Test func 从输入框开的没开成_清空了那句再开_不说旧的() async throws {
    let first = try await open("把报错改成中文"), task = try #require(first.cardID)
    try await finish(first, failed)
    #expect(try await body(task) == "把报错改成中文", "前提")
    try await store.updateCard(task) { $0.body = "" }
    #expect(try await open(nil, card: task, .replacing(first.id)).launch?.prompt == nil)
  }

  /// 那句话还只在上一次的请求里（卡上空着、看板上显示的就是它）：在卡上再开照旧说它，再开几次都一样。
  @Test(arguments: Last.allCases) func 从输入框开的_在卡上再开_照旧说那一句(last: Last) async throws {
    var launch = try await open("把报错改成中文")
    for _ in 0..<2 {
      launch = try await open(nil, card: launch.cardID, try await settle(launch, last))
      #expect(launch.launch?.prompt == "把报错改成中文")
    }
    try await finish(launch, failed)
    #expect(try await body(launch.cardID) == "把报错改成中文")
    #expect(try await store.card(try #require(launch.cardID))?.status == .todo)
  }

  /// 途中他把那件拖回了待办，或挂错会话又解开；随后没开成。
  @Test(arguments: [true, false]) func 途中动过去处_没开成_那句仍写到任务上(back: Bool) async throws {
    _ = try await store.recordMacPresence(host: "mac", bootID: TestBoot.id) { true }
    try await StateRecorder(store: store, hostID: "mac", timing: clock.timing, bootID: TestBoot.id).update(sessionID: "x", state: .settled, title: "x", hosted: true)
    let first = try await open("把报错改成中文"), task = try #require(first.cardID)
    clock.advance(.seconds(1))
    if back {
      try await store.setStatus(task, .todo)
    } else {
      try await store.bindSession("x", to: task)
      try await store.unbindSession(from: task)
    }
    try await finish(first, failed)
    #expect(try await body(task) == "把报错改成中文")
    #expect(try await store.card(task)?.status == .todo)
  }

  @Test(arguments: Last.allCases) func 在输入框里改了话再发_任务照现在这句(last: Last) async throws {
    let first = try await open("修乱序"), task = try #require(first.cardID)
    let second = try await open("先看日志", try await settle(first, last))
    #expect(second.cardID == task && second.launch?.prompt == "先看日志")
    #expect(second.launch?.name == nil, "会话叫的是旧的那句")
    #expect(try await store.name(of: try #require(try await store.card(task))).title == "先看日志")
    try await finish(second, failed)
    #expect(try await body(task) == "先看日志")
    #expect(try await store.card(task)?.status == .todo)
  }

  /// 手机上把一件还空着的任务交给 Agent，补了一句；没开成，在同一个输入框里再发。
  @Test(arguments: Last.allCases) func 交给Agent时补的那句_原样再发只说一遍(last: Last) async throws {
    let task = try await store.createTask("占位").id
    try await store.updateCard(task) { $0.body = "" }
    let again = try await settle(try await open("先看日志", card: task), last)
    #expect(try await open("先看日志", card: task, again).launch?.prompt == "先看日志")
  }

  enum Touched: CaseIterable { case deleted, step, rewritten, opened }

  /// 没开成之后那件被动过（删了、加了步骤、改了正文、在看板上开出了会话），他又在还开着的输入框里重发：另开一件，只说这一句，那件不动。
  @Test(arguments: Touched.allCases) func 那件被动过_在输入框里再发另开一件(touched: Touched) async throws {
    _ = try await store.recordMacPresence(host: "mac", bootID: TestBoot.id) { true }
    let first = try await open("修乱序"), task = try #require(first.cardID)
    try await finish(first, failed)
    switch touched {
    case .deleted: try await store.trashCard(task)
    case .step: _ = try await store.createTask("先复现", under: task)
    case .rewritten: try await store.updateCard(task) { $0.body = "修乱序\n先复现" }
    case .opened:
      let board = try await open(nil, card: task)
      try await finish(board, .succeeded)
      try await StateRecorder(store: store, hostID: "mac", timing: clock.timing, bootID: TestBoot.id)
        .update(sessionID: "x", state: .thinking, title: "x", launchToken: board.launch?.token, hosted: true)
      #expect(try await store.card(task)?.piSessionID == "x", "前提")
    }
    let left = try await store.card(task)
    let again = try await open("先看日志", .replacing(first.id))
    #expect(again.cardID != task && again.launch?.prompt == "先看日志")
    #expect(try await store.card(task) == left)
  }

  /// 带着一件任务开的，没开成后他从输入框里拿掉它、写了句话再发。
  @Test(arguments: Last.allCases) func 拿掉带着的任务再发_那件原样回到待办(last: Last) async throws {
    let task = try await store.createTask("看一下重连").id
    let second = try await open("先看日志", try await settle(try await open(nil, card: task), last))
    #expect(second.cardID != task && second.launch?.prompt == "先看日志")
    #expect(try await body(task) == "看一下重连")
    #expect(try await store.card(task)?.status == .todo)
  }

  /// 旧版本发来的请求没分开记哪些是另外说的：同以前，任务空着就整段写上。
  @Test(arguments: ["按钮蓝色", ""]) func 旧版本发来的没开成_任务空着才写(written: String) async throws {
    let task = try await store.createTask("占位").id
    try await store.updateCard(task) { $0.body = written }
    let old = #"{"project":"\#(Project.defaultID.uuidString)","prompt":"按钮蓝色","token":"t","agent":"pi","fast":false}"#
    clock.advance(.seconds(1))
    let launch = try await store.requestDelivery(old, to: SendTarget(kind: .piSession, name: "", ref: nil), on: "mac", mode: .start, card: task)
    try await finish(launch, failed)
    #expect(try await body(task) == "按钮蓝色")
  }
}
