import CueStore
import Foundation
import Testing

/// 规则 C：会话标题跟任务名，只由宿主对齐。
@Suite struct SessionTitleAlignTests {
  let fixture = try! Fixture()
  var store: CueStore { fixture.store }
  let process: SessionProcess? = SessionProcess(pid: 1, startedAt: 1)

  private func renames(_ session: String) async throws -> [String] {
    try await store.deliveryRequests(toSession: session).compactMap(\.config?.name)
  }

  private actor Seen {
    var modes: [String] = []
    func add(_ request: DeliveryRequest) { modes.append(request.mode.rawValue) }
  }

  /// 审查 review-life 发现 6：事已完成、会话正要随它休眠（结束请求还没被 Mac 领走），这时改事的名字，改名排在结束之后，Mac 先结束再按改名把它叫醒。
  @Test func 正要休眠时改任务名_不排改名_不把它叫醒() async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("旧名")
    try await recorder.update(sessionID: "x", state: .settled, title: "旧名", hosted: true, process: process)
    try await store.bindSession("x", to: task.id)
    try await store.setStatus(task.id, .done)
    #expect(try await store.deliveryRequests(toSession: "x").count { $0.mode == .known(.end) } == 1)

    try await store.updateCard(task.id) { $0.body = "新名" }
    #expect(try await renames("x").isEmpty, "正要休眠的会话不对齐标题")

    let seen = Seen()
    let executor = DeliveryExecutor(store: store, hostID: "mac", onIssue: { Issue.record("\($0)") }) { request, _ in
      await seen.add(request)
      if request.mode == .known(.end), let ref = request.target.ref { try? await recorder.end(sessionID: ref, confirming: request.coveredEndRequests) }
      return .succeeded
    }
    try await executor.start()
    try await eventually("都执行完") { try await store.deliveryRequests(toSession: "x").allSatisfy { !$0.isOpen } }
    await executor.stop()
    #expect(await seen.modes == ["end"], "只结束，没有改名把它叫醒")
  }

  /// 审查 review-life 发现 11：托管会话的进程闲置退出后记录仍是活着的，改任务名、绑定都会让 Mac 为改个名把进程拉起来。
  @Test func 托管会话闲置退出后改任务名_不为改名拉起来_接上进程时对齐() async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("修登录")
    try await recorder.update(sessionID: "x", state: .settled, title: "x", hosted: true, process: process)
    try await store.bindSession("x", to: task.id)
    #expect(try await renames("x") == ["修登录"], "进程接着：挂上有名任务就对齐")

    try await recorder.exited(sessionID: "x", spoke: true)
    try await store.updateCard(task.id) { $0.body = "登录页白屏" }
    #expect(try await renames("x") == ["修登录"], "进程不在：不为改名拉起来")

    try await recorder.update(sessionID: "x", state: .thinking, process: process)
    #expect(try await renames("x") == ["修登录", "登录页白屏"], "接上进程时对齐一次")
  }

  /// 审查 review-life 发现 10：Antigravity 不能改名，每次绑定、醒来、改任务名都推一条注定失败的改名。
  @Test func 这家不能改名就不对齐() async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("修登录")
    try await recorder.update(sessionID: "agy", state: .settled, title: "agy", agent: .agy, process: process)
    try await store.bindSession("agy", to: task.id)
    try await store.updateCard(task.id) { $0.body = "登录页白屏" }
    #expect(try await renames("agy").isEmpty)
  }

  /// 别的设备不推名字：手机改任务名只改卡，对齐等宿主收到卡。
  @Test func 不是宿主的这台改任务名_不写改名() async throws {
    let phone = try Fixture(directory: fixture.directory, host: nil).store
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("修登录")
    try await recorder.update(sessionID: "x", state: .settled, title: "修登录", process: process)
    try await store.bindSession("x", to: task.id)
    try await phone.updateCard(task.id) { $0.body = "登录页白屏" }
    #expect(try await phone.deliveryRequests(toSession: "x").compactMap(\.config?.name).isEmpty)
  }
}
