import CueStore
import Foundation
import Testing

/// 规则 C：会话标题跟任务名，只由宿主在接上进程、一轮开始时对齐（`alignedTitle` 给名字，Mac 上直接改）；任务改名本身不触发。
@Suite struct SessionTitleAlignTests {
  let fixture = try! Fixture()
  var store: CueStore { fixture.store }

  private func configs(_ session: String) async throws -> [DeliveryRequest] {
    try await store.deliveryRequests(toSession: session).filter { $0.mode == .known(.config) }
  }

  private actor Seen {
    var modes: [String] = []
    func add(_ request: DeliveryRequest) { modes.append(request.mode.rawValue) }
  }

  /// 审查 review-life 发现 6：事已完成、会话正要随它休眠（结束请求还没被 Mac 领走），这时改事的名字，改名排在结束之后，Mac 先结束再按改名把它叫醒。
  @Test func 正要休眠时改任务名_不排改名_不把它叫醒() async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("旧名")
    try await recorder.update(sessionID: "x", state: .settled, title: "旧名", hosted: true)
    try await store.bindSession("x", to: task.id)
    try await store.setStatus(task.id, .done)
    #expect(try await store.deliveryRequests(toSession: "x").count { $0.mode == .known(.end) } == 1)

    try await store.updateCard(task.id) { $0.body = "新名" }
    #expect(try await configs("x").isEmpty, "任务改名不排改名")
    #expect(try await store.alignedTitle(of: "x") == nil, "正要休眠的不对齐")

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

  /// 审查 review-life 发现 11 一并没了：改任务名、绑定都不写改名，闲置退出的托管会话不会为改个名被拉起来；它下一轮开始或接上进程时用新名字。
  @Test func 任务改名与绑定都不写改名_宿主下一轮用新名字() async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("修登录")
    try await recorder.update(sessionID: "x", state: .settled, title: "x", hosted: true)
    try await store.bindSession("x", to: task.id)
    try await recorder.exited(sessionID: "x", spoke: true)
    try await store.updateCard(task.id) { $0.body = "登录页白屏\n先查缓存" }
    #expect(try await configs("x").isEmpty)
    #expect(try await store.alignedTitle(of: "x") == "登录页白屏")
  }

  /// 审查 review-life 发现 10：Antigravity 不能改名，不对齐。
  @Test func 这家不能改名就不对齐() async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("修登录")
    try await recorder.update(sessionID: "agy", state: .settled, title: "agy", agent: .agy)
    try await store.bindSession("agy", to: task.id)
    #expect(try await store.alignedTitle(of: "agy") == nil)
  }

  /// 别的设备不对齐：手机上问不出名字，改任务名也只改卡。
  @Test func 不是宿主的这台不对齐() async throws {
    let phone = try Fixture(directory: fixture.directory, host: nil).store
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("修登录")
    try await recorder.update(sessionID: "x", state: .settled, title: "x")
    try await store.bindSession("x", to: task.id)
    try await phone.updateCard(task.id) { $0.body = "登录页白屏" }
    #expect(try await phone.alignedTitle(of: "x") == nil)
    #expect(try await phone.deliveryRequests(toSession: "x").filter { $0.mode == .known(.config) }.isEmpty)
    #expect(try await store.alignedTitle(of: "x") == "登录页白屏")
  }
}
