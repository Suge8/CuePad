import CueStore
import Foundation
import Testing

/// 规则 2：活着的会话一定有任务，只由宿主补；挂过任务、手上只剩关掉了的事的不补，按规则 A 收。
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
}
