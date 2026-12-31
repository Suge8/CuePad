@testable import CueStore
import Foundation
import Testing

/// 会话停下的各种样子（进程没了、被换下、步骤删了、Mac 关了）与 Cue 开下一步。
@Suite struct StepStopTests {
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

  /// 他把在跑的那条换成新会话（x 还在跑），新会话停了，定时又到点
  @Test func 换下的会话还在跑_定时不另开() async throws {
    let (recorder, project, _, _, _) = try await steps()
    let task = try await store.createTask("看看竞品", in: project).id
    try await recorder.update(sessionID: "x", state: .settled, title: "x", projectID: project, hosted: true)
    try await store.bindSession("x", to: task)
    try await recorder.update(sessionID: "x", state: .thinking)
    try await run({ request in
      guard let launch = request.launch else { return .succeeded }
      do { try await recorder.update(sessionID: "y", state: .settled, title: "y", projectID: project, launchToken: launch.token, hosted: true) } catch { Issue.record(error) }
      return .succeeded
    }) {
      let mine = try await store.startLeaf(task, fresh: true, host: "mac", cue: false).id
      _ = try await eventually(store, { try $0.deliveryRequest(mine)?.status }) { $0 == .known(.succeeded) }
    }
    await nextMillisecond()
    try await recorder.update(sessionID: "y", state: .thinking)
    await nextMillisecond()
    try await recorder.update(sessionID: "y", state: .settled)
    #expect(try await store.sessionState("x")?.state == .known(.thinking))
    await #expect(throws: CueStoreError.self) { try await store.startLeaf(task, fresh: true, host: "mac", cue: true) }
  }

  /// 删掉在跑的那一步
  @Test func 删掉在跑的一步_下一步不另开() async throws {
    let (recorder, project, _, first, second) = try await steps()
    try await recorder.update(sessionID: "x", state: .settled, title: "x", projectID: project, hosted: true)
    try await store.bindSession("x", to: first)
    try await recorder.update(sessionID: "x", state: .thinking)
    _ = try await store.trashCard(first)
    #expect(try await store.deliveryRequests().isEmpty, "没有请它停下或结束")
    #expect(try await store.sessionState("x")?.state == .known(.thinking))
    await #expect(throws: CueStoreError.self) { try await store.startLeaf(second, host: "mac", cue: true) }
  }

  /// 这一轮已跑完歇下，送达还在核对（Pi），进程退出 / App 重开
  @Test(arguments: [false, true]) func 跑完了送达还在核对_退出不算被打断(done: Bool) async throws {
    let (recorder, project, _, first, _) = try await steps()
    try await recorder.update(sessionID: "x", state: .settled, title: "x", projectID: project, hosted: true)
    try await store.bindSession("x", to: first)
    try await run({ _ in .confirming { _ in try? await Task.sleep(for: .seconds(1000)); return .succeeded } }) {
      let sent = try await store.speak("补一条证据", to: "x", card: first, host: "mac", cue: true).id
      _ = try await eventually(store, { try $0.deliveryRequest(sent)?.status }) { $0 == .known(.confirming) }
      await nextMillisecond()
      let opener = TurnOpener(delivery: sent, cue: true)
      try await recorder.update(sessionID: "x", state: .thinking, turnStartedAt: .now, turnOpener: opener)
      await nextMillisecond()
      try await recorder.update(sessionID: "x", state: .settled)
      if done { try await store.setStatus(first, .done) }
      try await recorder.exited(sessionID: "x", spoke: true)
      #expect(try await store.sessionState("x")?.state == .known(.settled))
      if done { #expect(try await store.card(first)?.completedAt != nil) }
    }
  }

  /// 交进去没开工进程没了，请求先记成未确认，后来在会话文件里读到这句
  @Test func 未确认先于退出_后读到送达_下一步开得了() async throws {
    let (recorder, project, _, first, second) = try await steps()
    try await recorder.update(sessionID: "x", state: .settled, title: "x", projectID: project, hosted: true)
    try await store.bindSession("x", to: first)
    try await run({ _ in .unconfirmed(DeliveryRequest.interruptedReason) }) {
      let id = try await store.speak("补一条证据", to: "x", card: first, host: "mac", cue: true).id
      _ = try await eventually(store, { try $0.deliveryRequest(id)?.status }) { $0 == .known(.unconfirmed) }
    }
    await nextMillisecond()
    try await recorder.exited(sessionID: "x", spoke: true)
    #expect(try await store.sessionState("x")?.state == .known(.interrupted), "没开工就没了")
    let sent = try #require(try await store.deliveryRequests().first)
    await nextMillisecond()
    try await store.writeDeliveryReceipts(SessionTranscript(
      sessionID: "x", messages: [ChatMessage(sessionID: "x", entryID: "e", seq: 1, role: .user, text: "补一条证据", at: .now, deliveryID: sent.id)], recap: Recap()))
    #expect(try await store.deliveryRequest(sent.id)?.status == .known(.succeeded))
    #expect(try await store.startLeaf(second, host: "mac", cue: true).target.ref == "x")
  }

  /// 定时任务上一次停在换下来（关着）的那台 Mac 上
  @Test(arguments: [WorkState.thinking, .waitingForUser]) func 上一次停在关着的Mac_定时还开得了(state: WorkState) async throws {
    let (_, project, _, _, _) = try await steps()
    let task = try await store.createTask("看看竞品", in: project).id
    let old = try await store.runtimeRecorder(on: "old", boot: "old-boot")
    try await old.update(sessionID: "x", state: .settled, title: "x", projectID: project, hosted: true)
    try await store.bindSession("x", to: task)
    try await old.update(sessionID: "x", state: state, question: state == .waitingForUser ? Question(promptID: "p", kind: .confirm, text: "继续？") : nil)
    _ = try await store.recordMacPresence(host: "old", bootID: "old-boot") { false }
    #expect(try await store.startLeaf(task, fresh: true, host: "mac", cue: true).mode == .known(.start))
  }

  /// 开场白送到后进程没了，一分钟内不带任务说一句"继续"：新进程上桥时不带 launchToken
  @Test(arguments: [true, false], [true, false]) func 开场后没了_说继续叫醒(thought: Bool, cue: Bool) async throws {
    let (recorder, project, _, first, second) = try await steps()
    let executor = DeliveryExecutor(store: store, hostID: "mac", onIssue: { Issue.record("\($0)") }) { request, _ in
      if let launch = request.launch {
        do { try await recorder.update(sessionID: "x", state: .settled, title: "x", projectID: project, launchToken: launch.token, hosted: true) } catch { Issue.record(error) }
      }
      return .succeeded
    }
    try await executor.start()
    let sent = try await store.startLeaf(first, host: "mac", cue: true).id
    _ = try await eventually(store, { try $0.deliveryRequest(sent)?.status }) { $0 == .known(.succeeded) }
    await nextMillisecond()
    if thought { try await recorder.update(sessionID: "x", state: .thinking) }
    try await recorder.exited(sessionID: "x", spoke: true)
    let go = try await store.speak("继续", to: "x", host: "mac", cue: cue).id
    _ = try await eventually(store, { try $0.deliveryRequest(go)?.status }) { $0 == .known(.succeeded) }
    try await recorder.update(sessionID: "x", state: .settled, title: "x", projectID: project, hosted: true)
    try await recorder.update(sessionID: "x", state: .thinking)
    await nextMillisecond()
    try await recorder.update(sessionID: "x", state: .settled)
    #expect(try await store.deliveryRequests().filter { $0.mode == .known(.end) }.isEmpty, "这一步没做完，却请会话休眠")
    await #expect(throws: Never.self, "这一轮停了，下一步开得了") { try await store.startLeaf(second, host: "mac", cue: true) }
  }

  /// 他在开工开出来的会话里说过话，再给这件任务开新会话（定时到点、他点交给新会话）：旧会话还在用也写得完。
  @Test(arguments: [WorkState.waitingForUser, .error, .thinking]) func 说过话的会话还在用_任务交给新会话(state: WorkState) async throws {
    let (recorder, project, _, _, _) = try await steps()
    let task = try await store.createTask("看看竞品", in: project).id
    let start = try await store.startLeaf(task, host: "mac", cue: false)
    try await recorder.update(sessionID: "x", state: .settled, title: "x", projectID: project, launchToken: start.launch!.token, hosted: true)
    try await store.finishDelivery(start, .succeeded, at: .now)
    await nextMillisecond()
    try await recorder.update(sessionID: "x", state: .thinking, turnStartedAt: .now)
    let said = try await store.speak("先看定价", to: "x", host: "mac")
    try await store.finishDelivery(said, .succeeded, at: .now)
    await nextMillisecond()
    if state != .thinking { try await recorder.update(sessionID: "x", state: state, question: state == .waitingForUser ? Question(promptID: "p", kind: .confirm, text: "继续？") : nil) }
    #expect(try await store.startLeaf(task, fresh: true, host: "mac", cue: false).mode == .known(.start))
  }

  /// 解绑出去、他自己在用的会话在跑，原任务开得了
  @Test func 解绑的会话自成一件事在跑_原任务开得了() async throws {
    let (recorder, project, _, first, second) = try await steps()
    try await recorder.update(sessionID: "x", state: .settled, title: "x", projectID: project, hosted: true)
    try await store.bindSession("x", to: first)
    try await store.unbindSession(from: first)
    try await store.setStatus(first, .done)
    let said = try await store.speak("另外问你个事", to: "x", host: "mac")
    try await store.finishDelivery(said, .succeeded, at: .now)
    try await recorder.update(sessionID: "x", state: .thinking)
    _ = try await store.startLeaf(second, fresh: true, host: "mac", cue: true)
  }

  /// 开工已被 Mac 领走、会话还没上桥时删掉这一步
  @Test func 正在开的一步被删_会话跑起来后下一步不开() async throws {
    let (recorder, project, _, first, second) = try await steps()
    let start = try await store.startLeaf(first, host: "mac", cue: true)
    _ = try await store.actionableDeliveries(for: "mac")
    _ = try #require(try await store.claimDelivery(start.id, host: "mac", until: .now.addingTimeInterval(600)))
    _ = try await store.trashCard(first)
    try await recorder.update(sessionID: "x", state: .thinking, title: "x", projectID: project, launchToken: start.launch!.token, hosted: true)
    await #expect(throws: CueStoreError.self) { try await store.startLeaf(second, host: "mac", cue: true) }
  }

  /// 会话为 A 开的，后来改去做 B、B 做完；再删掉 A，他又对这条会话说话
  @Test func 为甲开的会话做完乙_删掉甲后说话() async throws {
    let (recorder, project, _, _, _) = try await steps()
    let a = try await store.createTask("甲", in: project).id, b = try await store.createTask("乙", in: project).id
    let start = try await store.startLeaf(a, host: "mac", cue: false)
    try await recorder.update(sessionID: "x", state: .settled, title: "x", projectID: project, launchToken: start.launch!.token, hosted: true)
    try await store.finishDelivery(start, .succeeded, at: .now)
    await nextMillisecond()
    try await store.unbindSession(from: a)
    await nextMillisecond()
    try await store.bindSession("x", to: b)
    await nextMillisecond()
    try await store.setStatus(b, .done)
    await nextMillisecond()
    _ = try await store.trashCard(a)
    await nextMillisecond()
    _ = try await store.speak("再问一句", to: "x", host: "mac")
  }
}
