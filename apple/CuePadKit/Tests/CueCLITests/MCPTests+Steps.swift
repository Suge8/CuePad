#if os(macOS)
import CueStore
import Foundation
import Testing

extension MCPTests {
  @Test func stepsOfATaskContinueInTheSameSession() async throws {
    let sandbox = try Fixture(host: "mac-a")
    let store = sandbox.store
    let project = try await sandbox.project("演示")
    try await store.setDirectory("/tmp/demo", for: project.id)
    try await store.updateCueProfile {
      $0.hostID = "mac-a"
      $0.enabledAt = .now
    }
    let task = try await store.createTask("重写发布脚本", in: project.id)
    let first = try await store.createTask("调研", under: task.id), second = try await store.createTask("改脚本", under: task.id)
    let opening = try await store.requestLaunch(LaunchRequest(project: project.id, prompt: first.body, token: "first-step"), title: first.heading, on: "mac-a", card: first.id)
    try await store.recordMacPresence(host: "mac-a") { true }
    let recorder = StateRecorder(store: store, hostID: "mac-a")
    try await recorder.update(sessionID: "s1", state: .settled, title: "重写发布脚本", projectID: project.id, launchToken: opening.launch?.token, hosted: true)
    try await store.deleteDelivery(opening.id)
    try await Server.run(library: sandbox.directory) { server in
      _ = try await server.call("task", ["action": "done", "task": first.id.uuidString, "evidence": ["看完了"]])
      #expect(try await store.card(first.id)?.status == .done)
      #expect(try await store.deliveryRequests().isEmpty)

      try await store.updateCard(second.id) { $0.body += "\n照调研结论改 release.sh" }
      async let started = server.call("task", ["action": "start", "task": second.id.uuidString])
      let sent = try await eventually(store, { try $0.deliveryRequests() }) { !$0.isEmpty }
      #expect(sent.map(\.mode) == [.known(.send)] && sent.allSatisfy { $0.isFromCue && $0.target.ref == "s1" })
      #expect(sent.first?.content == "\(second.heading)\n照调研结论改 release.sh")
      #expect(try await store.card(second.id)?.piSessionID == nil)
      try await Server.run(library: sandbox.directory) { cue in
        let board = try await cue.call("task", ["action": "peek"])
        let peek = try await cue.call("task", ["action": "peek", "task": task.id.uuidString])
        let start = try await cue.refused("task", ["action": "start", "task": second.id.uuidString])
        let say = try await cue.refused("task", ["action": "say", "task": second.id.uuidString, "text": "还有"])
        #expect(board.contains("改脚本 › 发送中"), "\(board)")
        #expect(peek.contains("尚未确认") && start.contains("尚未确认") && say.contains("尚未确认"), "\(peek)\n\(start)\n\(say)")
      }

      let executor = DeliveryExecutor(store: store, hostID: "mac-a", onIssue: { Issue.record("\($0)") }) { [store] request, _ in
        _ = try? await store.recordSend(request.content, to: request.target, card: request.cardID)
        return .succeeded
      }
      try await executor.start()
      let said = try await started
      #expect(said.contains("已送达"), "\(said)")
      _ = try await eventually(store, { try $0.card(second.id)?.piSessionID }) { $0 == "s1" }
      await executor.stop()
      try await recorder.update(sessionID: "s1", state: .thinking)
      try await recorder.update(sessionID: "s1", state: .settled)

      let ends = { try await store.deliveryRequests().filter { $0.mode == .known(.end) }.compactMap(\.target.ref) }
      _ = try await server.call("task", ["action": "done", "task": second.id.uuidString, "evidence": ["改好了"]])
      #expect(try await ends() == ["s1"])
      _ = try await server.call("task", ["action": "done", "task": task.id.uuidString, "evidence": ["两步都做完了"]])
      #expect(try await store.card(task.id)?.status == .done)
      #expect(try await ends() == ["s1"])
    }
  }

  @Test func Cue不在上一步还没停下时开下一步() async throws {
    let sandbox = try Fixture(host: "mac-a")
    let store = sandbox.store
    let project = try await sandbox.project("演示")
    try await store.setDirectory("/tmp/demo", for: project.id)
    try await store.updateCueProfile {
      $0.hostID = "mac-a"
      $0.enabledAt = .now
    }
    try await store.recordMacPresence(host: "mac-a") { true }
    try await store.recordMacAgents(host: "mac-a", name: nil, [MacAgent(kind: .pi, model: nil, models: [])])
    let task = try await store.createTask("重写发布脚本", in: project.id)
    let first = try await store.createTask("调研", under: task.id), second = try await store.createTask("改脚本", under: task.id)
    try await Server.run(library: sandbox.directory) { server in
      _ = try await server.call("task", ["action": "start", "task": task.id.uuidString])
      let opening = try #require(try await store.deliveryRequests().first)
      #expect(opening.cardID == first.id && opening.mode == .known(.start))
      func refusesNext(_ why: Comment) async throws {
        for fresh in [false, true] {
          let said = try await server.refused("task", ["action": "start", "task": second.id.uuidString, "fresh": fresh])
          #expect(said.contains("调研"), why)
        }
        #expect(try await store.deliveryRequests().map(\.id) == [opening.id], why)
      }
      try await refusesNext("上一步的会话还在开")

      let recorder = StateRecorder(store: store, hostID: "mac-a")
      try await recorder.update(
        sessionID: "s1", state: .thinking, title: "重写发布脚本", projectID: project.id,
        turnOpener: TurnOpener(delivery: opening.id, cue: true), launchToken: opening.launch?.token, hosted: true)
      #expect(try await store.card(first.id)?.piSessionID == "s1")
      try await refusesNext("上一步在跑")
      try await recorder.update(sessionID: "s1", state: .waitingForUser, question: Question(promptID: "p", kind: .confirm, text: "继续？"))
      try await refusesNext("上一步在问")

      try await store.deleteDelivery(opening.id)
      try await recorder.update(sessionID: "s1", state: .settled)
      let next = try await store.startLeaf(second.id, host: "mac-a", cue: true)
      #expect(next.mode == .known(.send) && next.target.ref == "s1", "停下了：接着用它的会话")
    }
  }

  @Test func aLeftBehindSessionEnds() async throws {
    let sandbox = try Fixture(host: "mac-a")
    let store = sandbox.store
    let project = try await sandbox.project("演示")
    try await store.setDirectory("/tmp/demo", for: project.id)
    try await store.updateCueProfile {
      $0.hostID = "mac-a"
      $0.enabledAt = .now
    }
    let task = try await store.createTask("通知改版", in: project.id)
    let sound = try await store.createTask("增加系统提示音和提示窗", under: task.id)
    let settings = try await store.createTask("设置里加开关", under: task.id)
    let docs = try await store.createTask("写说明", under: task.id)
    let opening = try await store.requestLaunch(LaunchRequest(project: project.id, prompt: sound.body, token: "first-step"), title: sound.heading, on: "mac-a", card: sound.id)
    let recorder = StateRecorder(store: store, hostID: "mac-a")
    try await recorder.update(sessionID: "s1", state: .settled, title: "s1", projectID: project.id, launchToken: opening.launch?.token, hosted: true)
    try await store.deleteDelivery(opening.id)
    try await recorder.update(sessionID: "s3", state: .settled, title: "s3", projectID: project.id, hosted: true)
    try await store.recordMacAgents(host: "mac-a", name: nil, [MacAgent(kind: .pi, model: nil, models: [])])
    try await Server.run(library: sandbox.directory) { server in
      let ends = { try await store.deliveryRequests().filter { $0.mode == .known(.end) }.compactMap(\.target.ref).sorted() }

      _ = try await server.call("task", ["action": "done", "task": sound.id.uuidString, "evidence": ["提示音与提示窗都出来了"]])
      #expect(try await ends().isEmpty)

      _ = try await server.call("task", ["action": "start", "task": settings.id.uuidString, "fresh": true])
      let launch = try #require(try await store.deliveryRequests().first { $0.mode == .known(.start) })
      #expect(try await ends() == ["s1"])
      let executor = DeliveryExecutor(store: store, hostID: "mac-a", onIssue: { Issue.record("\($0)") }) { request, _ in
        guard request.mode == .known(.end), let ref = request.target.ref else { return .succeeded }
        do { try await recorder.end(sessionID: ref, confirming: request.coveredEndRequests) } catch { Issue.record(error) }
        return .succeeded
      }
      try await executor.start()
      _ = try await eventually(store, { try $0.deliveryRequests().map(\.status) }) { $0.allSatisfy { $0 == .known(.succeeded) } }
      await executor.stop()
      #expect(try await store.sessionState("s1")?.state == .known(.ended), "这件事换了新会话接着做，s1 落在后面，随之休眠")
      _ = try await recorder.update(sessionID: "s2", state: .settled, title: "设置里加开关", launchToken: launch.launch?.token, hosted: true)
      #expect(try await store.card(settings.id)?.piSessionID == "s2")

      _ = try await server.call("task", ["action": "done", "task": settings.id.uuidString, "evidence": ["开关能用"]])
      #expect(try await ends() == ["s1"])
      try await store.bindSession("s3", to: docs.id)
      #expect(try await ends() == ["s1", "s2"], "下一步交给了 s3：s2 手上没事了，随之休眠")

      _ = try await server.call("task", ["action": "done", "task": docs.id.uuidString, "evidence": ["说明写好了"]])
      #expect(try await ends() == ["s1", "s2", "s3"], "整件事做完，用过它的会话都休眠")
    }
  }
}
#endif
