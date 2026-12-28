@testable import CueStore
import Foundation
import Testing

/// 归 Cue 的会话停在一问上：要么 Cue 还欠着它、要么在「等你」里，不会两边都没有（`owedStops`）。审查（12-26）找到的几种会漏的先后。
@Suite struct OwedStopTests {
  let clock = ManualTiming()
  let fixture: Fixture
  var store: CueStore { fixture.store }
  let recorder: StateRecorder
  let x = SendTarget(kind: .piSession, name: "部署", ref: "x")

  init() throws {
    fixture = try Fixture(timing: clock.timing)
    recorder = StateRecorder(store: fixture.store, hostID: "mac", timing: clock.timing, bootID: TestBoot.id)
  }

  /// 交给 Cue 全权的会话 x 正在做「部署」。
  private func working() async throws -> UUID {
    try await store.updateCueProfile { [clock] in ($0.hostID, $0.enabledAt) = ("mac", clock.now) }
    _ = try await store.recordMacPresence(host: "mac", bootID: TestBoot.id) { true }
    let task = try await store.createTask("部署").id
    try await recorder.update(sessionID: "x", state: .thinking, title: "部署", turnStartedAt: clock.now, hosted: true)
    try await store.bindSession("x", to: task)
    try await store.setTier(.full, of: "x")
    clock.advance(.seconds(2))
    return task
  }

  private func asks(_ prompt: String, since: Date) async throws {
    try await recorder.update(
      sessionID: "x", state: .waitingForUser, question: Question(promptID: prompt, kind: .confirm, text: "允许吗？"), times: SessionTimes(stateSince: since, busySince: nil))
  }

  private func answers(_ prompt: String, _ outcome: DeliveryOutcome) async throws {
    clock.advance(.seconds(2))
    let answer = try await store.requestAnswer(Answer(promptID: prompt, value: .confirmed(true), question: "允许吗？"), to: x, on: "mac", cue: true)
    #expect(try await owed().isEmpty, "答案正送过去")
    try await store.finishDelivery(answer, outcome, at: clock.now)
  }

  private func owed() async throws -> [String?] { try await store.cueChanges(after: CueMarks(0)).changes.map { $0.session?.question?.promptID } }

  @Test func Cue收回头一问自己答了_接着的第二问照样欠着() async throws {
    _ = try await working()
    let since = clock.now
    try await asks("first", since: since)
    try await store.leaveToYou("x")
    #expect(try await store.takeBack("x"))
    #expect(try await owed() == ["first"], "收回来就是 Cue 的事")
    try await answers("first", .succeeded)
    try await asks("second", since: since)
    #expect(try await owed() == ["second"])
  }

  @Test func 会话那台的钟快一点_归Cue的一问照样当场叫醒它() async throws {
    _ = try await working()
    try await asks("ahead", since: clock.now + 2)
    #expect(try await owed() == ["ahead"])
  }

  @Test func 回答没确认_它还在问_照样欠着() async throws {
    _ = try await working()
    try await asks("only", since: clock.now)
    try await answers("only", .unconfirmed(ShownText("没有收到确认")))
    #expect(try await owed() == ["only"])
  }

  @Test func 他的话没确认_重发又没送到_照样在等你() async throws {
    _ = try await working()
    try await recorder.update(sessionID: "x", state: .error)
    try await store.leaveToYou("x")
    for outcome in [DeliveryOutcome.unconfirmed(ShownText("没有收到确认")), .failed(ShownText("没送到"))] {
      clock.advance(.seconds(2))
      let said = try await store.requestDelivery("继续", to: x, on: "mac")
      #expect(try await store.sessionsAwaitingReply().isEmpty, "话正送过去")
      try await store.finishDelivery(said, outcome, at: clock.now)
      #expect(try await store.sessionsAwaitingReply().map(\.sessionID) == ["x"])
    }
  }

  /// 他自己在聊的那一轮：停下先归他，一阵没接才轮到 Cue。
  @Test func 他开的那一轮在问_他还没接时Cue抢不了答_轮到了才答_收回的出等你() async throws {
    _ = try await working()
    let his = { TurnOpener(delivery: UUID(), cue: false) }
    func answer() async throws -> DeliveryRequest { try await store.speak("是", to: "x", host: "mac", answering: "mine", cue: true) }
    try await recorder.update(sessionID: "x", state: .thinking, turnStartedAt: clock.now, turnOpener: his())
    try await asks("mine", since: clock.now)
    #expect(try await owed().isEmpty)
    await #expect(throws: CueStoreError.questionIsHis("部署")) { _ = try await answer() }
    #expect(try await store.nextCueTurn(after: clock.now) == clock.now + CueDuty.patience)
    clock.advance(.seconds(CueDuty.patience))
    _ = try await store.recordMacPresence(host: "mac", bootID: TestBoot.id) { true }
    #expect(try await owed() == ["mine"])
    try await store.finishDelivery(answer(), .succeeded, at: clock.now)

    clock.advance(.seconds(2))
    try await recorder.update(sessionID: "x", state: .thinking, turnStartedAt: clock.now, turnOpener: his())
    try await recorder.update(sessionID: "x", state: .settled)
    try await store.writeTranscript(SessionTranscript(sessionID: "x", messages: [], recap: Recap(lastPrompt: "修首页", lastReply: "修好了", answeredAt: clock.now)))
    try await store.leaveToYou("x")
    #expect(try await store.sessionsAwaitingReply().map(\.sessionID) == ["x"])
    #expect(try await store.takeBack("x"))
    #expect(try await store.sessionsAwaitingReply().isEmpty)
  }

  /// Codex 问完不挡着手上的事：他的话交出去时开轮的记号先换成这句，旧的那一问要到这一轮开始才收起。其间不拿旧的那问叫醒 Cue。
  @Test func 他的话送到了_那一轮还没开始_旧的那一问不叫醒Cue() async throws {
    _ = try await working()
    try await asks("standing", since: clock.now)
    clock.advance(.seconds(2))
    let said = try await store.requestDelivery("按方案二", to: x, on: "mac")
    try await recorder.update(
      sessionID: "x", state: .waitingForUser, question: Question(promptID: "standing", kind: .confirm, text: "允许吗？"), turnOpener: TurnOpener(delivery: said.id, cue: false))
    clock.advance(.seconds(1))
    try await store.finishDelivery(said, .succeeded, at: clock.now)
    #expect(try await owed().isEmpty)
  }
}
