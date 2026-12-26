import CueStore
import Foundation
import Testing

/// 规则 2：新开的、开过一轮的会话一定有任务，只由宿主补；挂过任务、手上只剩关掉了的事的不补，按规则 A 收。
@Suite struct SessionFillTests {
  @Test func 升级前就活着_没任务的会话_宿主启动时都补一件_在问他的出现在等你() async throws {
    let before = try Fixture(host: nil), began = Date.now.addingTimeInterval(-1)
    let recorder = StateRecorder(store: before.store, hostID: "mac", bootID: "boot-1")
    try await recorder.update(sessionID: "s1", state: .waitingForUser, title: "任务会话层级梳理", question: Question(promptID: "p-1", kind: .confirm, text: "先拆哪一层？"), hosted: true)
    try await recorder.update(sessionID: "idle", state: .settled, title: "终端里刚开的", hosted: false)
    #expect(try await before.store.sessionOwners(["s1", "idle"]).isEmpty, "旧版本留下的样子：活着、没任务")

    let store = try Fixture(directory: before.directory, host: "mac").store
    _ = try store.launchMac(host: "mac", bootID: "boot-1") { _ in true }
    let task = try #require(try await store.sessionOwners(["s1"])["s1"]?.task, "宿主启动时补上")
    #expect(task.body.isEmpty && task.status == .inProgress)
    #expect(try await store.cueTally().held.contains(task.id), "出现在等你")
    let idle = try #require(try await store.sessionOwners(["idle"])["idle"]?.task, "刚开、还没说话的也补一件")
    #expect(idle.status == .inProgress)
    #expect(idle.startedAt.map { $0 >= began } == true, "从会话开出来算起，不从项目上一次有动静算起")
    #expect(try await store.deliveryRequests(toSession: "idle").isEmpty, "有了任务就不休眠")
  }

  /// 活着、闲着、没有留给你的回复、从没挂过任务的托管会话。新界面只列任务，补上之前它哪里都看不见。
  @Test func 升级前就活着_闲着从没挂过任务的托管会话_宿主启动时补一件_出现在进行中_项目先后不变() async throws {
    let before = try Fixture(host: nil)
    let old = before.store
    let home = try await old.createProject(name: "会话所在", color: "#111")
    let recorder = StateRecorder(store: old, hostID: "mac", bootID: "boot-1")
    try await recorder.update(sessionID: "s1", state: .thinking, title: "任务会话层级梳理", projectID: home.id, turnStartedAt: .now, hosted: true)
    await nextMillisecond()
    try await recorder.update(sessionID: "s1", state: .settled, hosted: true)
    await nextMillisecond()
    _ = try await old.createProject(name: "后来的", color: "#111")
    func order(_ store: CueStore) async throws -> [String] { try await store.projects().map(\.name).filter { $0 != "默认" } }
    #expect(try await order(old) == ["后来的", "会话所在"])
    #expect(try await old.sessionOwners(["s1"]).isEmpty)

    await nextMillisecond()
    let store = try Fixture(directory: before.directory, host: "mac").store
    _ = try store.launchMac(host: "mac", bootID: "boot-1") { _ in true }
    let task = try #require(try await store.sessionOwners(["s1"])["s1"]?.task, "宿主启动时补上")
    #expect(task.body.isEmpty && task.projectID == home.id && task.status == .inProgress)
    let tally = try await store.cueTally()
    #expect(tally.advancing.contains { $0.id == task.id } && !tally.held.contains(task.id), "出现在进行中")
    #expect(try await order(store) == ["后来的", "会话所在"], "补任务不算进展")
    #expect(try await store.deliveryRequests(toSession: "s1").isEmpty, "有了任务就不休眠")
  }

  /// 12-26：给一条从没挂过任务的旧会话换了个模型，它就以一件"进行中"出现在看板上，开始时间还是一个月前。叫醒它只为改名、跑一条命令时没人让它干活：
  /// 不补，办完接着睡。开了一轮才有事，从这一轮算起。
  @Test func 叫醒没任务的旧会话_没开新的一轮就不补_接着睡_开了才有事() async throws {
    let before = try Fixture(host: nil)
    let old = StateRecorder(store: before.store, hostID: "mac")
    try await old.update(sessionID: "old", state: .thinking, title: "一个月前聊的", turnStartedAt: .now, hosted: true)
    try await old.end(sessionID: "old")
    await nextMillisecond()

    let store = try Fixture(directory: before.directory, host: "mac").store, woke = Date.now
    let recorder = StateRecorder(store: store, hostID: "mac")
    try await recorder.update(
      sessionID: "old", state: .settled, title: "一个月前聊的", hosted: true,
      process: SessionProcess(pid: 1, startedAt: Int64(woke.timeIntervalSince1970 * 1_000_000)))
    #expect(try await store.tasks(.todo, .inProgress).flatMap(\.tasks).isEmpty, "没说话，看板上冒出一件")
    #expect(try await store.deliveryRequests(toSession: "old").filter { $0.mode == .known(.end) && $0.isOpen }.count == 1)

    await nextMillisecond()
    try await recorder.update(sessionID: "old", state: .thinking, turnStartedAt: .now)
    let task = try #require(try await store.sessionOwners(["old"])["old"]?.task, "开了一轮：看得见它在做")
    #expect(task.status == .inProgress && task.startedAt.map { $0 > woke } == true)
    #expect(try await store.deliveryRequests(toSession: "old").filter { $0.mode == .known(.end) && $0.isOpen }.isEmpty, "又有事做：休眠作罢")
  }
}
