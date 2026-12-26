#if os(macOS)
import CueStore
import Foundation
import Testing

extension MCPTests {
  @Test func peekGivesTheLatestReplyInFull() async throws {
    let sandbox = try Fixture()
    let store = sandbox.store
    let task = try await store.createTask("跑测试")
    try await store.linkCard(task.id, toSession: "s1")
    try await StateRecorder(store: store, hostID: "mac").update(sessionID: "s1", state: .settled, title: "跑测试")
    let older = String(repeating: "旧", count: 500), output = "结论：全部通过\n" + String(repeating: "过", count: 4500) + "\n证据：退出码 0"
    try await store.writeTranscript(SessionTranscript(
      sessionID: "s1",
      messages: [
        ChatMessage(sessionID: "s1", entryID: "1", seq: 1, role: .user, text: "跑一遍", at: .now),
        ChatMessage(sessionID: "s1", entryID: "2", seq: 2, role: .pi, text: older, at: .now),
        ChatMessage(sessionID: "s1", entryID: "3", seq: 3, role: .user, text: "贴输出", at: .now),
        ChatMessage(sessionID: "s1", entryID: "4", seq: 4, role: .pi, text: output, at: .now),
      ],
      recap: Recap()))
    try await Server.run(library: sandbox.directory) { server in
      let text = try await server.call("task", ["action": "peek", "task": task.id.uuidString])
      // 开头 1000 字与结尾 3000 字里的"过"都在、中间的没了：长串重复字符的子串查找不可靠，按个数比
      #expect(text.filter { $0 == "过" }.count == (output.prefix(1000) + output.suffix(3000)).filter { $0 == "过" }.count)
      #expect(text.contains("结论：全部通过") && text.contains("证据：退出码 0") && text.contains("中间截掉 \(output.count - 4000) 字"))
      #expect(!text.contains(older) && text.contains(String(older.prefix(200))))
    }
  }

  @Test func stepsSharingASessionListItOnce() async throws {
    let sandbox = try Fixture()
    let store = sandbox.store
    let task = try await store.createTask("逐页查死链")
    let first = try await store.createTask("查首页", under: task.id), second = try await store.createTask("查价格页", under: task.id)
    for step in [first, second] { try await store.linkCard(step.id, toSession: "s1") }
    _ = try await store.completeTask(first.id)
    try await StateRecorder(store: store, hostID: "mac").update(sessionID: "s1", state: .settled, title: "查死链")
    try await store.writeTranscript(SessionTranscript(
      sessionID: "s1",
      messages: [
        ChatMessage(sessionID: "s1", entryID: "1", seq: 1, role: .user, text: "查首页", at: .now),
        ChatMessage(sessionID: "s1", entryID: "2", seq: 2, role: .pi, text: "首页 3 个死链", at: .now),
      ],
      recap: Recap()))
    try await Server.run(library: sandbox.directory) { server in
      let text = try await server.call("task", ["action": "peek", "task": task.id.uuidString])
      #expect(text.components(separatedBy: "首页 3 个死链").count == 2, "\(text)")
      #expect(text.contains("「查首页」（\(first.id.shortID)）完成 · 会话同后面的一步"), "\(text)")
    }
  }

  @Test func cueSeesEveryOpenTaskGroupedByProject() async throws {
    let sandbox = try Fixture()
    let store = sandbox.store
    let project = try await sandbox.project("演示")
    let mine = try await store.createTask("用户自己的事", in: project.id)
    let home = try await store.createTask("默认项目里的事")
    await nextMillisecond()
    let done = try await store.createTask("做完的事", in: project.id)
    try await store.setStatus(done.id, .done)
    try await Server.run(library: sandbox.directory) { server in
      let text = try await server.call("task", ["action": "peek"])
      #expect(text.split(separator: "\n").filter { $0.hasPrefix("- ") }.map { String($0.prefix(while: { $0 != "（" })) } == ["- 用户自己的事", "- 默认项目里的事"])
      #expect(text.contains(mine.id.shortID) && text.contains(home.id.shortID) && !text.contains(done.heading))
      #expect(text.split(separator: "\n").filter { $0.hasSuffix("：") && !$0.hasPrefix("-") }.dropFirst().map(String.init) == ["演示：", "默认："])

      for index in 0..<70 { _ = try await store.createTask("事 \(index)") }
      let lines = try await server.call("task", ["action": "peek"]).split(separator: "\n")
      #expect(lines.count == 60)
      let shown = lines.filter { $0.hasPrefix("- ") }.count
      #expect(lines.last.map(String.init) == "还有 \(72 - shown) 件")
    }
  }

  @Test func theBoardShowsAndCueSpeaksToTheStepLastWorkedOn() async throws {
    let sandbox = try Fixture()
    let store = sandbox.store
    let task = try await store.createTask("加语言参数")
    let first = try await store.createTask("加 --lang", under: task.id), second = try await store.createTask("写 README", under: task.id)
    try await store.linkCard(first.id, toSession: "s1")
    try await store.linkCard(second.id, toSession: "s2")
    try await store.updateCueProfile { $0.hostID = "mac-a"; $0.enabledAt = .now }
    let recorder = try await store.runtimeRecorder(on: "mac-a", boot: UUID().uuidString)
    for session in ["s1", "s2"] { try await recorder.update(sessionID: session, state: .settled) }
    try await Server.run(library: sandbox.directory) { server in
      func shown(_ step: Card) async throws -> Bool { try await server.call("task", ["action": "peek"]).contains("· \(step.heading) ›") }

      _ = try await store.completeTask(first.id)
      #expect(try await shown(second))
      _ = try await store.completeTask(second.id)
      func finish(_ step: Card, atMinute minute: Int) throws {
        try RawDB(sandbox.directory.appending(path: "cuepad.db"))
          .exec("UPDATE cards SET completedAt = \(1_800_000_000_000 + minute * 60_000) WHERE id = '\(step.id.uuidString.lowercased())'")
      }
      try finish(first, atMinute: 0)
      try finish(second, atMinute: 1)
      #expect(try await shown(second))
      try await server.call("task", ["action": "say", "task": task.id.uuidString, "text": "补一句说明"])
      #expect(try await store.deliveryRequests().filter { $0.mode == .known(.send) }.map(\.target.ref) == ["s2"])
      try finish(first, atMinute: 2)
      #expect(try await shown(first))
    }
  }
}
#endif
