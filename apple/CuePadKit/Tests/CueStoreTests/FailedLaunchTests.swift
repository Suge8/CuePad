import CueStore
import Foundation
import Testing

/// 没开成的会话就是一件还没开始的任务：宿主把开会话的请求判成失败时，为它开的那件回到待办、那句话写进正文；
/// 之后它是一件普通的待办（名字来自正文、点"开始"走普通的开始、删了能撤销）。
@Suite struct FailedLaunchTests {
  let fixture = try! Fixture()
  var store: CueStore { fixture.store }

  private func failedLaunch(_ said: String, token: String) async throws -> (task: UUID, request: DeliveryRequest) {
    let project = try await store.createProject(name: "圆桌", color: "#111")
    let executor = DeliveryExecutor(store: store, hostID: "mac", onIssue: { Issue.record("\($0)") }) { _, _ in .failed(ShownText("没登录")) }
    try await executor.start()
    let launch = try await store.requestLaunch(LaunchRequest(project: project.id, prompt: said, token: token), title: "圆桌", on: "mac")
    let launchID = launch.id
    _ = try await eventually(store, { try $0.deliveryRequest(launchID)?.status }) { $0 == .known(.failed) }
    await executor.stop()
    return (try #require(launch.cardID), launch)
  }

  @Test func 开会话没开成_那件回到待办_那句话写进正文() async throws {
    let said = "把登录页的报错文案改成中文"
    let (task, _) = try await failedLaunch(said, token: "t0")
    let card = try #require(try await store.card(task))
    #expect(card.body == said)
    #expect(card.status == .todo)
    #expect(try await store.name(of: card).title == said)
    #expect(try await store.pendingLaunches(of: [task]).isEmpty, "名字来自正文，不再借那条失败的请求")
  }

  @Test func 删卡再撤销_没开成的那句话还在() async throws {
    let said = "把登录页的报错文案改成中文"
    let (task, _) = try await failedLaunch(said, token: "t1")
    let change = try #require(try await store.trashCard(task))
    try await store.undo(change)
    let back = try #require(try await store.card(task))
    #expect(back.deletedAt == nil)
    #expect(try await store.name(of: back).title == said, "撤销删除后那句话（名字、开工要说的）还在")
  }

  @Test func 给没开成的卡起名再开始_那句话随正文发出() async throws {
    try await store.recordMacAgents(host: "mac", name: nil, [MacAgent(kind: .pi, model: nil, models: [])])
    let said = "把登录页的报错文案改成中文，英文的那几处也一起"
    let (task, _) = try await failedLaunch(said, token: "t9")
    try await store.updateCard(task) { $0.body = "登录页文案\n" + $0.body }

    let retry = try await store.startLeaf(task, host: "mac")
    #expect(retry.launch?.prompt?.contains(said) == true, "卡上起了个名，那句话（真正要做的）也要发出去：\(retry.launch?.prompt ?? "nil")")
    #expect(retry.cardID == task, "开始的就是这件待办，不另建")
  }

  @Test func 请求在路上时删卡_撤得回就撤_不开出来再关() async throws {
    let project = try await store.createProject(name: "圆桌", color: "#111")
    let launch = try await store.requestLaunch(LaunchRequest(project: project.id, prompt: "改文案", token: "t10"), title: "圆桌", on: "mac")
    let task = try #require(launch.cardID)
    let change = try #require(try await store.trashCard(task))
    #expect(try await store.deliveryRequest(launch.id) == nil, "还没被 Mac 领走：随删卡撤回")
    try await store.undo(change)
    let back = try #require(try await store.card(task))
    #expect(back.body == "改文案", "撤回的那句写回了卡上，撤销删除时还在")
    #expect(back.status == .todo)
  }
}
