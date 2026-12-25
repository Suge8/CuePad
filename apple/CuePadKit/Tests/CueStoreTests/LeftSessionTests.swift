@testable import CueStore
import Foundation
import Testing

/// 会话离开一件任务（交给新会话、解绑）前后，它自己那件事与他写的话都不丢。
@Suite struct LeftSessionTests {
  let fixture = try! Fixture()
  var store: CueStore { fixture.store }
  private func base() async throws -> (StateRecorder, UUID) {
    let recorder = try await store.runtimeRecorder(on: "mac")
    try await store.recordMacAgents(host: "mac", name: nil, [MacAgent(kind: .pi, model: nil, models: [])])
    return (recorder, try await store.createProject(name: "演示", color: "blue").id)
  }

  /// 没起名的会话（他直接开的），出错 / 歇着时交给新会话
  @Test(arguments: [WorkState.error, .settled, .thinking], [false, true]) func 没起名的事交给新会话(state: WorkState, spoke: Bool) async throws {
    let (recorder, project) = try await base()
    let first = try await store.requestLaunch(LaunchRequest(project: project, prompt: "看看这个", token: UUID().uuidString, agent: .pi), title: "", on: "mac")
    try await recorder.update(sessionID: "x", state: .settled, title: "看看这个", projectID: project, launchToken: first.launch!.token, hosted: true)
    try await store.finishDelivery(first, .succeeded, at: .now)
    await nextMillisecond()
    try await recorder.update(sessionID: "x", state: .thinking, turnStartedAt: .now)
    if spoke {
      let said = try await store.speak("再看看", to: "x", host: "mac")
      try await store.finishDelivery(said, .succeeded, at: .now)
    }
    await nextMillisecond()
    if state != .thinking { try await recorder.update(sessionID: "x", state: state) }
    let task = try #require(try await store.tasks(boundTo: "x").first?.task.id)
    _ = try await store.requestLaunch(
      LaunchRequest(project: project, prompt: "接着做", token: UUID().uuidString, agent: .pi), title: "", on: "mac", card: task)
    #expect(try await store.card(task)?.deletedAt == nil, "要交出去的那件被收进回收站")
    #expect(try await store.deliveryRequests().filter { $0.mode == .known(.start) }.count == 2, "刚写下的开新会话请求被撤了")
  }

  /// 走查（12-25）：Cue 开的会话额度用完，他交给新会话，档位从「Cue 全权」悄悄变成「自己来」。
  @Test func 交给新会话_档位跟着这件事走() async throws {
    let (recorder, project) = try await base()
    let task = try await store.createTask("写诗", in: project).id
    let first = try await store.startLeaf(task, host: "mac", cue: true)
    try await recorder.update(sessionID: "x", state: .settled, title: "写诗", projectID: project, launchToken: first.launch!.token, hosted: true)
    try await store.finishDelivery(first, .succeeded, at: .now)
    #expect(try await store.chosenTiers()["x"] == .full, "前提：Cue 开的是全权")
    let next = try await store.requestLaunch(LaunchRequest(project: project, prompt: "接着做", token: UUID().uuidString, agent: .pi), title: "", on: "mac", card: task)
    try await recorder.update(sessionID: "y", state: .thinking, title: "写诗", projectID: project, launchToken: next.launch!.token, hosted: true)
    try await store.finishDelivery(next, .succeeded, at: .now)
    try await eventually("新会话挂上这件事") { try await store.card(task)?.piSessionID == "y" }
    #expect(try await store.chosenTiers()["y"] == .full)
  }

  /// 走查（12-25）：删掉正在做的任务，Agent 还在后台接着跑。
  @Test(arguments: [WorkState.thinking, .waitingForUser, .settled]) func 删掉任务_没停下的会话当场结束(state: WorkState) async throws {
    let (recorder, project) = try await base()
    let task = try await store.createTask("长跑", in: project).id
    try await recorder.update(sessionID: "x", state: .settled, title: "长跑", projectID: project, hosted: true)
    try await store.bindSession("x", to: task)
    try await recorder.update(sessionID: "x", state: state, turnStartedAt: .now)
    let losing = try await store.sessionsLosing(toTrash: [task]).map(\.sessionID)
    #expect(losing == (state == .settled ? [] : ["x"]), "界面按它问不问")
    _ = try await store.trashCards([task], stoppingBusy: true)
    #expect(try await store.deliveryRequests().filter { $0.mode == .known(.end) && $0.target.ref == "x" }.count == 1)
  }

  /// 会话为甲开的，解绑出去单独聊着；之后他把甲做完 / 删掉
  @Test(arguments: ["做完", "删掉"]) func 解绑出去的会话_原任务了结后仍有自己的事(how: String) async throws {
    let (recorder, project) = try await base()
    let a = try await store.createTask("甲", in: project).id
    let start = try await store.startLeaf(a, host: "mac", cue: false)
    try await recorder.update(sessionID: "x", state: .settled, title: "x", projectID: project, launchToken: start.launch!.token, hosted: true)
    try await store.finishDelivery(start, .succeeded, at: .now)
    await nextMillisecond()
    try await recorder.update(sessionID: "x", state: .thinking, turnStartedAt: .now)
    try await store.unbindSession(from: a)
    await nextMillisecond()
    let said = try await store.speak("另外问你个事", to: "x", host: "mac")
    try await store.finishDelivery(said, .succeeded, at: .now)
    await nextMillisecond()
    try await recorder.update(sessionID: "x", state: .settled)
    let own = try #require(try await store.tasks(boundTo: "x").first { $0.task.id != a }?.task.id)
    await nextMillisecond()
    if how == "做完" { try await store.setStatus(a, .done) } else { _ = try await store.trashCard(a) }
    #expect(try await store.card(own)?.deletedAt == nil, "他单独聊的那件被收掉了")
    #expect(try await store.deliveryRequests().filter { $0.mode == .known(.end) }.isEmpty, "会话被请去休眠")
    await nextMillisecond()
    _ = try await store.speak("接着刚才的", to: "x", host: "mac")
    if how == "做完" { #expect(try await store.card(a)?.completedAt != nil, "对单独的会话说话，把做完的甲重开了") }
  }

  /// 刚答了它的提问、还没开工，定时到点
  @Test func 刚答了提问_定时不另开() async throws {
    let (recorder, project) = try await base()
    let task = try await store.createTask("甲", in: project).id
    try await recorder.update(sessionID: "x", state: .settled, title: "x", projectID: project, hosted: true)
    try await store.bindSession("x", to: task)
    try await recorder.update(sessionID: "x", state: .waitingForUser, question: Question(promptID: "p", kind: .confirm, text: "继续？"))
    _ = try await store.speak("是", to: "x", host: "mac", answering: "p")
    await #expect(throws: CueStoreError.self) { try await store.startLeaf(task, fresh: true, host: "mac", cue: true) }
  }
}
