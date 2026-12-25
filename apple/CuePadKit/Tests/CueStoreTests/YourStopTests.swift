@testable import CueStore
import Foundation
import Testing

/// 他叫停的活归他（`CueDuty.stoppedByYou`），直到有人再对它说话。三轮审查（12-25）各找到一种按时刻认会漏的：请求按期清掉、同伴来问、后台的活还在跑。
@Suite struct YourStopTests {
  let clock = ManualTiming()
  let fixture: Fixture
  var store: CueStore { fixture.store }
  let recorder: StateRecorder

  init() throws {
    fixture = try Fixture(timing: clock.timing)
    recorder = StateRecorder(store: fixture.store, hostID: "mac", timing: clock.timing, bootID: TestBoot.id)
  }

  /// 交给 Cue 全权的会话正在干一句话开的活。
  private func working() async throws {
    let task = try await store.createTask("长跑").id
    _ = try await store.recordMacPresence(host: "mac", bootID: TestBoot.id) { true }
    try await recorder.update(sessionID: "x", state: .settled, title: "长跑", hosted: true)
    try await store.bindSession("x", to: task)
    try await store.setTier(.full, of: "x")
    try await speaks()
  }

  private func pressesStop() async throws -> UUID {
    try await store.requestStop(of: SendTarget(kind: .piSession, name: "长跑", ref: "x"), on: "mac").id
  }

  /// Mac 办他按下的那次停止；`meanwhile` 是停的这段时间里发生的事。
  private func handles(_ stop: UUID, meanwhile: @escaping @Sendable () async throws -> Void) async throws {
    let executor = DeliveryExecutor(store: store, hostID: "mac", timing: clock.timing, onIssue: { Issue.record("\($0)") }) { _, _ in
      do { try await meanwhile() } catch { Issue.record(error) }
      return .succeeded
    }
    try await executor.start()
    try await eventually("停止请求办完") { try await store.deliveryRequest(stop)?.isOpen != true }
    await executor.stop()
  }

  /// 他按停止；停下时后台还有活的先进"等子代理"。一分钟后那条停止请求已按期清掉。
  private func stopped(leaving state: WorkState) async throws {
    try await working()
    try await handles(try await pressesStop()) { [recorder] in _ = try await recorder.update(sessionID: "x", state: state) }
    clock.advance(.seconds(65))
    try await store.deleteExpiredDeliveries(host: "mac")
  }

  private func speaks() async throws {
    clock.advance(.seconds(1))
    try await recorder.update(sessionID: "x", state: .thinking, turnStartedAt: clock.now, turnOpener: TurnOpener(delivery: UUID(), cue: true))
    clock.advance(.seconds(5))
  }

  private func settles() async throws {
    try await recorder.update(sessionID: "x", state: .settled)
    try await store.writeTranscript(SessionTranscript(sessionID: "x", messages: [], recap: Recap(lastPrompt: "跑", lastReply: "停了", answeredAt: clock.now)))
  }

  private func told() async throws -> [CueChange.Kind] { try await store.cueChanges(after: CueMarks(0)).map(\.kind) }

  @Test func 停下时后台还有活_之后歇下_又自己跑了一轮_都不报给Cue() async throws {
    try await stopped(leaving: .delegating)
    try await settles()
    #expect(try await told() == [])
    clock.advance(.seconds(1))
    try await recorder.update(sessionID: "x", state: .thinking, turnStartedAt: clock.now)
    try await settles()
    #expect(try await told() == [], "后台的活交回来，Agent 自己接着说的那一轮")
  }

  @Test func 停下时后台还有活_它来要批准_问的是他() async throws {
    try await stopped(leaving: .delegating)
    try await recorder.update(sessionID: "x", state: .waitingForUser, question: Question(promptID: "p", kind: .confirm, text: "允许吗？"))
    #expect(try await told() == [])
  }

  @Test func 停下时后台还有活_进程没了记成被打断_不报给Cue() async throws {
    try await stopped(leaving: .delegating)
    try await recorder.exited(sessionID: "x", spoke: true)
    #expect(try await store.sessionState("x")?.state == .known(.interrupted), "前提")
    #expect(try await told() == [])
  }

  @Test func 重新选一档就是重新交给Cue() async throws {
    try await stopped(leaving: .settled)
    try await settles()
    #expect(try await told() == [])
    try await store.setTier(.full, of: "x")
    #expect(try await told() == [.settled])
  }

  @Test func 停止还在办他就重新选了档_以选的为准() async throws {
    try await working()
    try await handles(try await pressesStop()) { [store] in try await store.setTier(.full, of: "x") }
    try await settles()
    #expect(try await told() == [.settled])
  }

  @Test func Mac不在线时按的停止过期了_不算到后来换的那件活上() async throws {
    try await working()
    let stop = try await pressesStop()
    try await speaks()
    clock.advance(.seconds(3600))
    try await handles(stop) { Issue.record("过期的不该执行") }
    try await settles()
    #expect(try await told() == [.settled])
  }

  @Test func 再对它说话_做完照旧报给Cue() async throws {
    try await stopped(leaving: .settled)
    try await settles()
    try await speaks()
    try await settles()
    #expect(try await told() == [.settled])
  }

  /// 叫来帮忙的不是借它答一句：叫它的那句就是它的活，再叫一次是另一件。
  @Test func 停过帮手一次_再叫它来出了错_照样提醒他() async throws {
    _ = try await store.recordMacPresence(host: "mac", bootID: TestBoot.id) { true }
    _ = try await store.updateCueProfile { [clock] in ($0.hostID, $0.enabledAt) = ("mac", clock.now) }
    let project = try await store.createProject(name: "Work", color: "blue").id
    try await store.recordMacAgents(host: "mac", name: nil, [MacAgent(kind: .codex, model: nil, models: [])])
    func helper(_ state: WorkState, by call: DeliveryRequest, token: String? = nil) async throws {
      clock.advance(.seconds(1))
      try await recorder.update(
        sessionID: "helper", state: state, title: "helper", projectID: project, turnStartedAt: state == .thinking ? clock.now : nil,
        turnOpener: TurnOpener(delivery: call.id, cue: false), launchToken: token, hosted: true, agent: .codex)
    }
    let said = try await store.requestDelivery("改完让 @Codex 看", to: SendTarget(kind: .piSession, name: "caller", ref: "caller"), on: "mac")
    try await store.seedLanded([said.id])
    try await recorder.update(sessionID: "caller", state: .thinking, title: "caller", projectID: project, hosted: true, agent: .claudeCode)

    let first = try await store.call(.codex, saying: "看看", ticket: said.id)
    try await store.seedLanded([first.id])
    try await helper(.thinking, by: first, token: first.launch?.token)
    let stop = try await store.requestStop(of: SendTarget(kind: .piSession, name: "helper", ref: "helper"), on: "mac")
    try await handles(stop.id) { [store] in try await store.cutCalls(to: "helper") }
    try await helper(.settled, by: first)

    let second = try await store.call(.codex, saying: "再看看", ticket: said.id)
    try await store.seedLanded([second.id])
    try await helper(.thinking, by: second)
    try await helper(.error, by: second)
    let failed = try #require(try await store.sessionsLeftToYou().first { $0.sessionID == "helper" })
    #expect(try await store.flagLeftToYou(failed, host: "mac") != nil)
  }

  /// 从开工到歇下的一轮；`reply` 空着是一句没说就被叫停，`read` 为假是会话文件还没读到。
  private func turn(_ seq: Int64, _ prompt: String, _ reply: String, opener: UUID = UUID(), read: Bool = true) async throws {
    clock.advance(.seconds(5))
    let start = clock.now
    try await recorder.update(sessionID: "x", state: .thinking, turnStartedAt: start, turnOpener: TurnOpener(delivery: opener, cue: false), hosted: true)
    clock.advance(.seconds(5))
    let end = clock.now
    clock.advance(.seconds(1))
    try await recorder.update(sessionID: "x", state: .settled)
    guard read else { return }
    try await store.writeTranscript(SessionTranscript(sessionID: "x", messages: [
      ChatMessage(sessionID: "x", entryID: "u\(seq)", seq: seq * 2, role: .user, text: prompt, at: start, deliveryID: opener),
      reply.isEmpty ? ChatMessage(sessionID: "x", entryID: "s\(seq)", seq: seq * 2 + 1, role: .system, text: ChatNotice.stopped.rawValue, at: end)
        : ChatMessage(sessionID: "x", entryID: "p\(seq)", seq: seq * 2 + 1, role: .pi, text: reply, at: end),
    ], recap: Recap(lastPrompt: prompt, lastReply: reply, answeredAt: end)))
  }

  /// 审查（12-25）：卡上写着「已停下」的，被同伴问过一句，又写成更早那一轮的回答；头一轮就停的，写成答同伴的话。
  @Test(arguments: [true, false]) func 一句没说就叫停_被同伴问过后仍写已停下(answeredBefore: Bool) async throws {
    _ = try await store.recordMacPresence(host: "mac", bootID: TestBoot.id) { true }
    if answeredBefore { try await turn(1, "数到五", "数到了 5。") }
    try await turn(2, "再数一遍", "")
    let stopped = try #require(try await store.sessionState("x"))
    #expect(SessionShown(stopped).silent && stopped.yourReply == "")
    let asking = try await store.insertDelivery(
      "日志放哪了", to: SendTarget(kind: .piSession, name: "x", ref: "x"), on: "mac", mode: .send,
      origin: .session("asker", turn: UUID(), over: stopped.yourStop, loan: Loan(from: stopped.work)))
    try await turn(3, "日志放哪了", "在 /var/log", opener: asking.id)
    let asked = try #require(try await store.sessionState("x"))
    #expect(asked.askedBy == "asker" && SessionShown(asked).silent && asked.yourReply == "", "写的是 \(asked.yourReply ?? "nil")")
  }

  @Test func 上一轮一句没说_这一轮刚歇下回答还没读到_不写已停下() async throws {
    _ = try await store.recordMacPresence(host: "mac", bootID: TestBoot.id) { true }
    try await turn(1, "数到五", "")
    try await turn(2, "再数一遍", "数到了 5。", read: false)
    let settled = try #require(try await store.sessionState("x"))
    #expect(!settled.answered && !SessionShown(settled).silent)
  }
}
