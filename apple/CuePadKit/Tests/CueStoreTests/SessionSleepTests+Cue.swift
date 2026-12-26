import CueStore
import Foundation
import Testing

/// Cue 值班、这题归 Cue 答时他把事点完成，宿主等 Cue；Cue 不再答（关掉、出错、它的 Mac 离线、档位改了）之后，宿主再判（`followHostedSessions`）。
extension SessionSleepTests {
  private var asking: Question { Question(promptID: "p-1", kind: .confirm, text: "先修哪一个？") }

  /// Cue 在 cue-mac 上值班；宿主 mac 上的会话 x 挂着修登录、在问他，这题归 Cue 答。
  private func cueAnswering(_ store: CueStore, timing: Timing = .system) async throws -> (recorder: StateRecorder, task: UUID) {
    _ = try store.launchMac(host: "mac", bootID: "boot-1") { _ in true }
    try await store.recordMacPresence(host: "cue-mac") { true }
    try await store.recordMacAgents(host: "cue-mac", name: nil, [MacAgent(kind: .pi, model: nil, models: [])])
    try await store.enableCue(on: "cue-mac", moving: true)
    let recorder = try await store.runtimeRecorder(on: "mac", timing: timing)
    let task = try await store.createTask("修登录")
    try await recorder.update(sessionID: "x", state: .settled, title: "x", hosted: true)
    try await store.bindSession("x", to: task.id)
    try await store.setTier(.full, of: "x")
    try await recorder.update(sessionID: "x", state: .waitingForUser, question: asking)
    #expect(try await store.sessionState("x")?.waitsForCue(try await store.cueDuty()) == true, "前提：这题归 Cue")
    return (recorder, task.id)
  }

  /// 审查 review-life 第五轮发现 3：Cue 值班、这题归 Cue 答时他把事点完成，宿主等 Cue；随后 Cue 不再值班（关掉、出错、它的 Mac 离线）或档位改了，
  /// 题归他了：宿主（Cue 不在这台上）再判一次，重开那件事进等你（原来没人再判：会话活着、在问他、哪里都看不见）。
  @Test(arguments: ["off", "error", "offline", "tier"])
  func 等Cue答的那题_Cue不再答之后_宿主再判_重开那件事(change: String) async throws {
    let task = try await cueAnswering(store).task
    let initial = try await store.hostWatch(on: "mac")
    #expect(initial.waitingForCue == ["x"])
    let following = Task { [store] in try await store.followHostedSessions(from: initial) }
    defer { following.cancel() }
    try await store.setStatus(task, .done)
    #expect(try await ends("x").isEmpty, "Cue 正要答：先不动")

    switch change {
    case "off": try await store.updateCueProfile { $0.enabledAt = nil }
    case "error": try await store.setCueState(.error, detail: "额度用完")
    case "offline": try await store.recordMacPresence(host: "cue-mac") { false }
    default: try await store.setTier(.yours, of: "x")
    }
    #expect(try await store.sessionState("x")?.waitsForCue(try await store.cueDuty()) == false, "前提：题归他了")
    try await eventually("那件事重开进等你") { try await store.card(task)?.status == .inProgress }
    #expect(try await ends("x").filter(\.isOpen).isEmpty)
    #expect(try await store.cueTally().held.contains(task))
  }

  /// 审查 review-life 第七轮：Cue 的 Mac 离线时库里没有任何写入（上一条的"离线"写了一条不在线的记录），只是时间走过它的在线期限：宿主照样再判。
  @Test func Cue的Mac到期离线_没有任何写入_宿主照样再判() async throws {
    let clock = ManualTiming()
    let fixture = try Fixture(timing: clock.timing)
    let store = fixture.store
    let task = try await cueAnswering(store, timing: clock.timing).task
    let following = Task { [store] in try await store.followHostedSessions(from: try await store.hostWatch(on: "mac")) }
    defer { following.cancel() }
    try await store.setStatus(task, .done)
    #expect(try await ends("x").isEmpty, "Cue 正要答：先不动")
    clock.advance(.seconds(MacPresence.lifetime / 2))
    _ = try await store.recordMacPresence(host: "mac", bootID: TestBoot.id) { true }
    clock.advance(.seconds(MacPresence.lifetime / 2 + 1))
    #expect(try await store.cueDuty()?.shift == .asleep, "前提：Cue 的 Mac 已过在线期限")
    #expect(try await store.macOnline("mac"), "前提：宿主自己按时续了在线")
    try await eventually("那件事重开进等你") { try await store.card(task)?.status == .inProgress }
  }

  /// 审查 review-life 第七轮：宿主 App 没开（没有跟随）时 Cue 下班，App 再开时启动那一遍（launchMac → settleHostedSessions）：
  /// 题归他了，该重开进等你；现在按"事做完了"请它随任务休眠，题没了。
  /// 接受（第九轮）：只在宿主 App 关着、托管进程没随 App 退出、这期间 Cue 下班同时发生时出现。
  @Test func App没开时Cue下班_重开App那一遍_那道题重开进等你() async throws {
    let task = try await cueAnswering(store).task
    try await store.setStatus(task, .done)
    #expect(try await ends("x").isEmpty, "Cue 正要答：先不动")
    try await store.updateCueProfile { $0.enabledAt = nil }
    _ = try store.launchMac(host: "mac", bootID: TestBoot.id) { _ in true }
    let status = try await store.card(task)?.status
    let sleeping = try await ends("x").filter(\.isOpen)
    #expect(try await store.sessionState("x")?.state == .known(.waitingForUser), "前提：同一次开机，会话还在问他")
    withKnownIssue("接受：App 关着时 Cue 下班，重开 App 后在问他的会话被结束、那件事不重开") {
      #expect(status == .inProgress && sleeping.isEmpty, "题归他了：该重开进等你，却被请随任务休眠（题没了）")
    }
  }

  /// 审查 review-life 第七轮：Cue 值班来回开关，那件事只重开一次、不请休眠；Cue 回来把题答完之后，他点过的"完成"不再回来，要他再点一次。
  /// 接受（第九轮）：Cue 掉线一次（它那台 Mac 合盖超过 10 分钟）就会这样，不会反复重开；要修得记下"为什么重开"，为这一条加状态不划算。
  @Test func Cue值班来回开关_那件事只重开一次_Cue回来答完之后() async throws {
    let (recorder, task) = try await cueAnswering(store)
    let following = Task { [store] in try await store.followHostedSessions(from: try await store.hostWatch(on: "mac")) }
    defer { following.cancel() }
    try await store.setStatus(task, .done)
    for round in 1...3 {
      try await store.updateCueProfile { $0.enabledAt = nil }
      try await eventually("第 \(round) 次下班后重开") { try await store.card(task)?.status == .inProgress }
      try await store.enableCue(on: "cue-mac", moving: true)
      try await Task.sleep(for: .milliseconds(200))
    }
    try await recorder.update(sessionID: "x", state: .thinking)
    try await recorder.update(sessionID: "x", state: .settled)
    #expect(try await ends("x").isEmpty, "来回开关时请过随任务休眠")
    let after = try await store.card(task)
    withKnownIssue("接受：Cue 掉线一次重开了他点过完成的事，Cue 回来答完也不恢复") {
      #expect(after?.status == .done, "他点过完成；Cue 掉线一次重开了它，Cue 回来答完题之后这件事仍在进行中，要他再点一次")
    }
  }
}
