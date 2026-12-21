import CueStore
import Foundation
import Testing

/// 规则 2：在用的会话一定有任务，只由宿主补。
@Suite struct SessionFillTests {
  /// 真实库里的那一条：升级前就活着、等他看、没任务。新版式下它在补上之前哪里都不出现。
  @Test func 升级前就活着_在问他却没任务的会话_宿主启动时补一件_出现在等你() async throws {
    let before = try Fixture(host: nil)
    let recorder = StateRecorder(store: before.store, hostID: "mac", bootID: "boot-1")
    try await recorder.update(sessionID: "s1", state: .waitingForUser, title: "任务会话层级梳理", question: Question(promptID: "p-1", kind: .confirm, text: "先拆哪一层？"), hosted: true)
    try await recorder.update(sessionID: "idle", state: .settled, title: "终端里刚开的", hosted: false)
    #expect(try await before.store.sessionOwners(["s1"]).isEmpty, "旧版本留下的样子：活着、在问他、没任务")

    let store = try Fixture(directory: before.directory, host: "mac").store
    _ = try store.launchMac(host: "mac", bootID: "boot-1") { _ in true }
    let task = try #require(try await store.sessionOwners(["s1"])["s1"]?.task, "宿主启动时补上")
    #expect(task.body.isEmpty && task.status == .inProgress)
    #expect(try await store.cueTally().held.contains(task.id), "出现在等你")
    #expect(try await store.sessionOwners(["idle"]).isEmpty, "闲着的不补")
    #expect(try await store.deliveryRequests(toSession: "idle").isEmpty, "从没挂过任务的也不随谁休眠：他自己在终端里开的不替他关")
  }
}
