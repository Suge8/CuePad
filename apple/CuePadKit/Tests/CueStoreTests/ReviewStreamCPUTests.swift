import CueStore
import CueText
import Foundation
import Synchronization
import Testing

/// 审查 review-life stream-cpu（PR #630）：收窄的两份订阅进出候选集都要醒；任务名的标题行与原正则同一结果。
extension SessionSleepTests {
  private var reviewQuestion: Question { Question(promptID: "p-1", kind: .confirm, text: "先修哪一个？") }

  /// Cue 在 cue-mac 上值班；宿主 mac 上的会话 x 挂着修登录、在干活，这条会话归 Cue 全权答。
  private func reviewWorking() async throws -> (recorder: StateRecorder, task: UUID) {
    _ = try store.launchMac(host: "mac", bootID: "boot-1") { _ in true }
    try await store.recordMacPresence(host: "cue-mac") { true }
    try await store.recordMacAgents(host: "cue-mac", name: nil, [MacAgent(kind: .pi, model: nil, models: [])])
    try await store.enableCue(on: "cue-mac", moving: true)
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("修登录")
    try await recorder.update(sessionID: "x", state: .thinking, title: "x", hosted: true)
    try await store.bindSession("x", to: task.id)
    try await store.setTier(.full, of: "x")
    return (recorder, task.id)
  }

  /// 宿主先盯着（App 开着），会话之后才停下问他、这题归 Cue：盯着的那份（hostWatch）被叫醒、读到它（进入候选集）。
  @Test func 审流_宿主先盯着_会话之后才停下问他_盯着的那份读到它() async throws {
    let (recorder, _) = try await reviewWorking()
    let subscribed = Signal()
    let seen = Task { [store] in
      try await eventually(store, { try $0.hostWatch(on: "mac").waitingForCue }, subscribed: subscribed) { $0 == ["x"] }
    }
    try await eventually("订阅读过第一遍") { subscribed.isRaised }
    try await recorder.update(sessionID: "x", state: .waitingForUser, question: reviewQuestion)
    _ = try await seen.value
  }

  /// 同一条的用户后果：宿主先盯着，会话之后才问他、这题归 Cue；他点完成后 Cue 下班：宿主再判，重开那件事进等你。
  @Test func 审流_宿主先盯着_会话之后才问他_Cue下班后宿主仍重开那件事() async throws {
    let (recorder, task) = try await reviewWorking()
    let initial = try await store.hostWatch(on: "mac")
    #expect(initial.waitingForCue.isEmpty)
    let following = Task { [store] in try await store.followHostedSessions(from: initial) }
    defer { following.cancel() }
    await quietPeriod(.milliseconds(300))
    try await recorder.update(sessionID: "x", state: .waitingForUser, question: reviewQuestion)
    _ = try await eventually(store, { try $0.hostWatch(on: "mac").waitingForCue }) { $0 == ["x"] }
    await quietPeriod(.milliseconds(300))
    try await store.setStatus(task, .done)
    #expect(try await ends("x").isEmpty, "Cue 正要答：先不动")
    try await store.updateCueProfile { $0.enabledAt = nil }
    try await eventually("那件事重开进等你") { try await store.card(task)?.status == .inProgress }
  }

  /// 「留给你回」推到手机的那份（sessionsLeftToYou）开着时，会话才停下出错：读到它（进入）；它接着干活：去掉（离开）。
  @Test func 审流_留给你回的那份_开着时会话才停下_读到它_接着干活去掉() async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    try await recorder.update(sessionID: "s1", state: .thinking, title: "s1", hosted: true)
    let last = Mutex<Set<String>?>(nil)
    let watching = Task { [store] in
      for try await left in store.observe({ try $0.sessionsLeftToYou() }) { last.withLock { $0 = Set(left.map(\.sessionID)) } }
    }
    defer { watching.cancel() }
    try await eventually("订阅读过第一遍") { last.withLock { $0 } == [] }
    try await recorder.update(sessionID: "s1", state: .error)
    try await eventually("停下出错：留给你回") { last.withLock { $0 } == ["s1"] }
    try await recorder.update(sessionID: "s1", state: .thinking)
    try await eventually("接着干活：不再留给你回") { last.withLock { $0 } == [] }
  }

  /// 任务名的标题行：行首的编号记号与原正则（`\d` 认"数字"字，含中文数字、罗马数字、上标、数字后带组合符号的字）剥得一样。
  @Test(arguments: ["一. 需求分析", "二) 设计", "十. 收尾", "Ⅷ. 第八章", "². 上标", "1\u{20E3}. 按键", "1\u{301}. 组合", "12\u{301}. 组合"])
  func 审流_任务名的编号记号与原正则剥得一样(line: String) {
    let expected = line.replacing(/^(>\s*|[-*+]\s+(\[[ xX]?\]\s*)?|\d+[.)]\s+)+/, with: "")
    #expect(CueSummary.plainTitle(of: line) == expected)
  }
}
