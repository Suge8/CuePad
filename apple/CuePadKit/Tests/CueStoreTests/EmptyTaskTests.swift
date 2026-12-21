import CueStore
import CueText
import Foundation
import Testing

/// 规则 3："空任务"只有一个定义，自动删的只是它。
@Suite struct EmptyTaskTests {
  let fixture = try! Fixture()
  var store: CueStore { fixture.store }

  /// 审查 review-life 发现 8：正文第一行是截图（图片引用的替代文字为空）的任务被当成"空任务"，并入、撤回开会话时被硬删。
  @Test func 首行是截图的任务不是空任务_撤回开会话与并入都不删它() async throws {
    let body = CueFormat.imageMarkup(key: "abc.png") + "\n登录页的报错文案要改成中文"
    #expect(!CueSummary.plainTitle(of: body).isEmpty, "标题行是一张图")

    let project = try await store.createProject(name: "圆桌", color: "#111")
    let shot = try await store.createTask(body, in: project.id)
    let launch = try await store.requestLaunch(LaunchRequest(project: project.id, prompt: nil, token: "t2"), title: "圆桌", on: "mac", card: shot.id)
    #expect(try await store.withdrawDelivery(launch.id))
    #expect(try await store.card(shot.id) != nil, "撤回开会话：带截图和说明的任务被当成空任务硬删了")

    let recorder = try await store.runtimeRecorder(on: "mac")
    let other = try await store.createTask("修登录", in: project.id)
    try await recorder.update(sessionID: "x", state: .settled, title: "x", projectID: project.id, hosted: true)
    let held = try await store.createTask(body, in: project.id)
    try await store.bindSession("x", to: held.id)
    try? await store.bindSession("x", to: other.id)
    #expect(try await store.card(held.id) != nil, "并入：会话手上那件带截图的任务被当成空任务硬删了")
  }
}
