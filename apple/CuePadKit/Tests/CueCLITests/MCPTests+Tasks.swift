#if os(macOS)
import CueStore
import Foundation
import Testing

extension MCPTests {
  @Test func taskReferencesRespectProjectsAndDistinguishFinishingFromEnding() async throws {
    let sandbox = try Fixture(host: "mac-a")
    let store = sandbox.store
    let alpha = try await sandbox.project("甲")
    let beta = try await sandbox.project("乙")
    try await store.updateCueProfile { $0.hostID = "mac-a"; $0.enabledAt = .now }
    let recorder = StateRecorder(store: store, hostID: "mac-a")
    try await recorder.update(sessionID: "free-session", state: .thinking, title: "空闲会话", hosted: true)
    try await recorder.update(sessionID: "free-session", state: .settled)
    try await Server.run(library: sandbox.directory) { server in
      let first = try await server.call("task", ["action": "add", "title": "同名任务", "project": "甲"])
      let second = try await server.call("task", ["action": "add", "title": "同名任务", "project": "乙"])
      let cards = try await store.tasks(.todo).flatMap(\.tasks).filter { $0.heading == "同名任务" }
      let a = try #require(cards.first { $0.projectID == alpha.id })
      let b = try #require(cards.first { $0.projectID == beta.id })
      #expect(first.contains(a.id.shortID) && second.contains(b.id.shortID) && a.id != b.id)
      #expect(try await server.call("task", ["action": "add", "title": "同名任务", "project": "甲"]).contains(a.id.shortID))
      #expect(try await store.tasks(.todo).flatMap(\.tasks).filter { $0.heading == "同名任务" }.count == 2)
      #expect(try await server.refused("task", ["action": "done", "session": a.id.uuidString]).contains("做完任务给 task"))
      #expect(try await store.card(a.id)?.status == .todo)
      #expect(try await server.refused("task", ["action": "done", "session": "free-session"]).contains("还在用"), "它有自己的任务：会话随那件事收尾")
      #expect(try await store.deliveryRequests().isEmpty)
      _ = try await server.call("task", ["action": "done", "task": a.id.uuidString, "evidence": ["完成"], "session": "none"])
      #expect(try await store.card(a.id)?.status == .done)
      #expect(try await store.card(b.id)?.status == .todo)
      #expect(try await server.refused("task", ["action": "unknown"]) == "task 没有 unknown：可用 add / edit / start / bind / unbind / say / peek / stop / wait / leave / take / done / tier")
    }
  }

  /// 自己没有会话的一件：要说清在哪做成的才收得了，说清了点它就停在那条会话里那一段后面；早先没记的能补。
  @Test func 在别的会话里顺手做成的_说清在哪_点它就到那一段() async throws {
    let sandbox = try Fixture(host: "mac-a"), store = sandbox.store
    try await store.updateCueProfile { $0.hostID = "mac-a"; $0.enabledAt = .now }
    let recorder = StateRecorder(store: store, hostID: "mac-a")
    try await recorder.update(sessionID: "host", state: .thinking, title: "查清发话超时", hosted: true)
    try await recorder.update(sessionID: "host", state: .settled)
    let said = ["先看日志", "顺带核对了服务器指纹，\n两边**一致**", "超时也修好了"].enumerated().map { index, text in
      ChatMessage(sessionID: "host", entryID: "\(index)", seq: Int64(index), role: .pi, text: text, at: .now)
    }
    try await store.writeTranscript(SessionTranscript(sessionID: "host", messages: said, recap: Recap()))
    let early = try await store.createTask("早先做完的")
    _ = try await store.finishTask(early.id, evidence: ["核过了"], answeredRequests: nil)
    let task = try await store.createTask("核对服务器指纹")
    try await Server.run(library: sandbox.directory) { server in
      let done = ["action": "done", "task": task.id.uuidString, "evidence": ["两边一致"]] as [String: Any]
      #expect(try await server.refused("task", done).contains("在哪做成的"))
      #expect(try await server.refused("task", done.merging(["session": "host", "quote": "没说过的话"]) { $1 }).contains("没有 quote 这句"))
      #expect(try await store.card(task.id)?.status == .todo)
      try await server.call("task", done.merging(["session": "host", "quote": "核对了服务器指纹， 两边**一致**"]) { $1 })
      try await server.call("task", ["action": "done", "task": early.id.uuidString, "session": "host", "quote": "先看日志"])
    }
    for (id, passage) in [(task.id, said[1].id), (early.id, said[0].id)] {
      let talk = try await store.talk(of: id)
      #expect(talk?.session.sessionID == "host" && talk?.finish == id)
      #expect(try await store.finishedTasks(in: "host", titled: nil).first { $0.id == id }?.passage == passage)
    }
  }

  /// 他这一轮说的要求进得了正文，进不了就在结果里说，不悄悄丢掉。
  @Test func 他这一轮的话_没摘不建_已有同名的说明没写进去() async throws {
    let sandbox = try Fixture()
    try await sandbox.store.updateCueProfile {
      $0.hostID = "mac-a"
      $0.enabledAt = .now
    }
    try await sandbox.store.addCueMessage(.you, text: "修好登录页，按钮改成蓝色")
    try await Server.run(library: sandbox.directory) { server in
      for said in [nil, [], [""]] as [[String]?] {
        try await server.refused("task", ["action": "add", "title": "修好登录页", "body": "x"].merging(said.map { ["said": $0] } ?? [:]) { $1 })
      }
      try await server.call("task", ["action": "add", "title": "修好登录页", "said": ["none"], "body": "原文"])
      let again = try await server.call("task", ["action": "add", "title": "修好登录页", "said": ["按钮改成蓝色"]])
      #expect(again.contains("没写进去") && again.contains("append"), "\(again)")
      try await server.call("task", ["action": "edit", "task": "修好登录页", "append": "按钮改成蓝色"])
      let body = try await sandbox.store.tasks(.todo).flatMap(\.tasks).first { $0.heading == "修好登录页" }?.body
      #expect(body == "修好登录页\n原文\n\n按钮改成蓝色")
    }
  }

  /// 别的任务里已有同名的一步：不猜是不是它，让 Cue 写明；没写明的、有会话在做的都不动。
  @Test func 同名的一步_写明是它才拿出来单独成一件() async throws {
    let sandbox = try Fixture(host: "mac-a"), store = sandbox.store
    try await store.updateCueProfile { $0.hostID = "mac-a"; $0.enabledAt = .now }
    let whole = try await store.createTask("发布 1.2", steps: ["跑测试", "改脚本"])
    let steps = try await store.children(of: whole.id)
    try await StateRecorder(store: store, hostID: "mac-a").update(sessionID: "s1", state: .thinking, title: "改脚本", hosted: true)
    try await store.bindSession("s1", to: steps[1].id)
    try await Server.run(library: sandbox.directory) { server in
      let why = try await server.refused("task", ["action": "add", "title": "跑测试", "body": "官网仓库的测试全跑一遍"])
      #expect(why.contains("from:\(steps[0].id.shortID)"), "\(why)")
      try await server.refused("task", ["action": "add", "title": "改脚本", "from": steps[1].id.uuidString])
      #expect(try await store.children(of: whole.id).map(\.body) == ["跑测试", "改脚本"])

      try await server.call("task", ["action": "add", "title": "跑全部测试", "from": steps[0].id.uuidString, "body": "和改脚本同时做"])
      #expect(try await store.children(of: whole.id).map(\.heading) == ["改脚本"])
      let own = try #require(try await store.card(steps[0].id))
      #expect(own.parentID == nil && own.body == "跑全部测试\n和改脚本同时做")
    }
  }

  /// 他说还有问题，Cue 先重开再说话：写任务、写会话都一样，会话在做的那件回到进行中。
  @Test(arguments: ["task", "session"]) func 重开做完的再对它说话_回到进行中(by key: String) async throws {
    let sandbox = try Fixture(host: "mac-a"), store = sandbox.store
    try await store.updateCueProfile { $0.hostID = "mac-a"; $0.enabledAt = .now }
    _ = try await store.recordMacPresence(host: "mac-a", bootID: SystemBoot.id) { true }
    let task = try await store.createTask("修登录")
    try await StateRecorder(store: store, hostID: "mac-a", bootID: SystemBoot.id).update(sessionID: "s1", state: .settled, title: "登录会话", hosted: true)
    try await store.bindSession("s1", to: task.id)
    try await store.setStatus(task.id, .done)
    try await Server.run(library: sandbox.directory) { server in
      let executor = DeliveryExecutor(store: store, hostID: "mac-a", onIssue: { Issue.record("\($0)") }) { _, _ in .succeeded }
      try await server.call("task", ["action": "edit", "task": task.id.uuidString, "reopen": true])
      #expect(try await store.card(task.id)?.status == .todo)
      try await executor.start()
      defer { Task { await executor.stop() } }
      try await server.call("task", ["action": "say", key: key == "task" ? task.id.uuidString : "s1", "text": "再修一下"])
      #expect(try await store.card(task.id)?.status == .inProgress)
    }
  }

  @Test func cueStopsLeavesAndTakesBackASession() async throws {
    let sandbox = try Fixture()
    let store = sandbox.store
    try await store.updateCueProfile { $0.hostID = "mac-a"; $0.enabledAt = .now }
    let recorder = try await store.runtimeRecorder(on: "mac-a", boot: UUID().uuidString, minInterval: .zero)
    try await recorder.update(sessionID: "working-session", state: .thinking, title: "工作会话", hosted: true)
    try await Server.run(library: sandbox.directory) { server in
      #expect(try await server.call("task", ["action": "stop", "session": "working-session"]).contains("停下这一轮"))
      #expect(try await store.deliveryRequests().contains { $0.mode == .known(.stop) && $0.target.ref == "working-session" })
      try await recorder.update(sessionID: "working-session", state: .settled)
      #expect(try await server.call("task", ["action": "leave", "session": "working-session"]).contains("留给他回"))
      #expect(try await store.cueState()?.left.contains { $0.sessionID == "working-session" } == true)
      #expect(try await server.call("task", ["action": "take", "session": "working-session"]).contains("已收回"))
      #expect(try await store.cueState()?.left.isEmpty == true)
      #expect(try await server.refused("task", ["action": "take", "session": "working-session"]).contains("不用收回"))
    }
  }

  @Test func cueBindsExistingTaskWithoutSending() async throws {
    let sandbox = try Fixture()
    let store = sandbox.store
    let task = try await store.createTask("已有任务")
    try await StateRecorder(store: store, hostID: "mac-a").update(sessionID: "session-one", state: .thinking, title: "已有会话", hosted: true)
    try await Server.run(library: sandbox.directory) { server in
      let args = ["action": "bind", "task": task.id.uuidString, "session": "session-one"]
      _ = try await server.call("task", args)
      let started = try #require(try await store.card(task.id)?.startedAt)
      _ = try await server.call("task", args)
      #expect(try await store.card(task.id)?.piSessionID == "session-one")
      #expect(try await store.card(task.id)?.startedAt == started)
      #expect(try await store.deliveryRequests().isEmpty, "不发正文，也不发改名：会话的名字在宿主下一轮开始时对齐")
      #expect(try await server.refused("task", ["action": "start", "task": task.id.uuidString, "session": "session-one"]).contains("session"))
      _ = try await server.refused("task", ["action": "bind", "task": task.id.uuidString, "session": "missing-session"])
      _ = try await server.refused("task", ["action": "unbind", "task": UUID().uuidString])
      _ = try await server.call("task", ["action": "unbind", "task": task.id.uuidString])
      #expect(try await store.card(task.id)?.piSessionID == nil)
      #expect(try await store.deliveryRequests().isEmpty)
    }
  }

  @Test func cueAddingATaskForASessionLeavesNothingWhenItCannotBind() async throws {
    let sandbox = try Fixture()
    let store = sandbox.store
    let home = try await sandbox.project("甲")
    _ = try await sandbox.project("乙")
    try await StateRecorder(store: store, hostID: "mac-a").update(sessionID: "s1", state: .settled, title: "修登录", projectID: home.id, hosted: true)
    func added() async throws -> [Card] { try await store.tasks(.todo, .inProgress, .done).flatMap(\.tasks).filter { $0.heading == "修好登录页" } }
    try await Server.run(library: sandbox.directory) { server in
      let args: [String: any Sendable] = ["action": "add", "title": "修好登录页", "steps": ["复现", "补测试"], "session": "s1"]
      try await server.refused("task", args.merging(["project": "乙"]) { $1 })
      #expect(try await added().isEmpty, "说没成的那次什么都不留")

      _ = try await server.call("task", args)
      let task = try #require(try await added().first)
      #expect(try await added().count == 1 && task.projectID == home.id)
      let steps = try await store.children(of: task.id)
      #expect(steps.map(\.heading) == ["复现", "补测试"] && steps.map(\.piSessionID) == ["s1", nil])
    }
  }

  @Test func cueMovesATaskFromTheDefaultProjectIntoAnother() async throws {
    let sandbox = try Fixture()
    let store = sandbox.store
    let project = try await sandbox.project("greet")
    try await store.setDirectory("/tmp/greet", for: project.id)
    try await store.updateCueProfile {
      $0.hostID = "mac-a"
      $0.enabledAt = .now
    }
    try await store.recordMacAgents(host: "mac-a", name: nil, [MacAgent(kind: .pi, model: nil, models: [])])
    try await Server.run(library: sandbox.directory) { server in
      try await server.call("task", ["action": "add", "title": "加问候语", "steps": ["写文案"], "body": "先看现有问候"])
      let task = try #require(try await store.tasks(.todo).flatMap(\.tasks).first { $0.heading == "加问候语" }).id
      let taskID = task.uuidString
      let step = try #require(try await store.children(of: task).first)
      #expect(try await store.card(task)?.projectID == Project.defaultID)
      #expect(try await store.card(task)?.body == "加问候语\n先看现有问候")

      _ = try await server.call("task", ["action": "edit", "task": taskID, "project": "greet"])
      for id in [task, step.id] { #expect(try await store.card(id)?.projectID == project.id) }
      _ = try await server.call("task", ["action": "start", "task": taskID])
      #expect(try await store.deliveryRequests().first?.launch?.project == project.id)

      try await StateRecorder(store: store, hostID: "mac-a").update(sessionID: "s9", state: .settled, projectID: project.id)
      try await store.bindSession("s9", to: step.id)
      #expect(try await server.refused("task", ["action": "start", "task": taskID]).contains("say"))
      #expect(try await store.deliveryRequests().count == 1)
    }
  }

  @Test func cueFinishesATopTaskAndReportsIt() async throws {
    let sandbox = try Fixture()
    let store = sandbox.store
    let project = try await sandbox.project("演示")
    try await store.updateCueProfile {
      $0.hostID = "mac-a"
      $0.enabledAt = .now
    }
    let task = try await store.createTask("修好登录页", in: project.id)
    let launch = try await store.requestLaunch(LaunchRequest(project: project.id, prompt: nil, token: "fix-login"), title: task.heading, on: "mac-a", card: task.id)
    try await StateRecorder(store: store, hostID: "mac-a").update(
      sessionID: "s1", state: .settled, title: "修好登录页", projectID: project.id, launchToken: launch.launch?.token, hosted: true)
    try await store.deleteDelivery(launch.id)
    try await Server.run(library: sandbox.directory) { server in
      try await server.refused("task", ["action": "done", "task": task.id.uuidString])
      for bad in [["一", "二", "三", "四"], ["登录测试 12 个全过，另外把注册页、找回密码页也顺手都改好了"]] {
        try await server.refused("task", ["action": "done", "task": task.id.uuidString, "evidence": bad])
      }
      #expect(try await store.card(task.id)?.status != .done)
      #expect(try await store.cueMessages().isEmpty)

      let evidence = ["登录测试 12 个全过", "截图里错误提示对上了"]
      for _ in 0..<2 { _ = try await server.call("task", ["action": "done", "task": task.id.uuidString, "evidence": evidence]) }
      #expect(try await store.card(task.id)?.status == .done)
      let reports = try await store.cueMessages().filter { $0.author == .known(.cue) }
      #expect(reports.count == 1)
      let report = try #require(reports.first)
      #expect(report.taskID == task.id)
      #expect(report.text == "「修好登录页」已完成\n\n- 登录测试 12 个全过\n- 截图里错误提示对上了")
      let ends = try await store.deliveryRequests().filter { $0.mode == .known(.end) }
      #expect(ends.compactMap(\.target.ref) == ["s1"] && ends.allSatisfy { $0.hostID == "mac-a" }, "宿主请它随任务休眠")
    }
  }
}
#endif
