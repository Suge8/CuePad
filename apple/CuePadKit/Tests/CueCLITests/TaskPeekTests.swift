#if os(macOS)
import CueStore
import Foundation
import Testing

@testable import CueCLI

@Suite struct TaskPeekTests {
  private func say(_ sb: Fixture, _ session: String, _ replies: [(text: String, at: Date)]) async throws {
    try await sb.store.writeTranscript(SessionTranscript(
      sessionID: session,
      messages: replies.enumerated().map { index, reply in
        ChatMessage(sessionID: session, entryID: "\(index)", seq: Int64(index), role: .pi, text: reply.text, at: reply.at)
      },
      recap: Recap()))
  }

  private func send(_ sb: Fixture, _ session: String, _ title: String) async throws {
    let url = sb.directory.appending(path: "\(title).md")
    try Data("# \(title)".utf8).write(to: url)
    _ = try await sb.store.addPreviews([(url: url, title: title)], sessionID: session)
  }

  private func moment() async -> Date {
    await nextMillisecond()
    return Date()
  }

  @Test func showsEachStepWithItsSessionFinalReplyAndFilesWithoutTouchingAnything() async throws {
    let sb = try Fixture()
    let store = sb.store
    let task = try await store.createTask("上线新版本")
    let backup = try await store.createTask("备份数据库", under: task.id), cutover = try await store.createTask("切流量", under: task.id)
    let recorder = StateRecorder(store: store, hostID: "mac")
    try await recorder.update(sessionID: "s1", state: .settled, title: "备份", agent: .claudeCode)
    try await recorder.update(sessionID: "s2", state: .thinking, title: "切流量", agent: .codex)
    try await store.linkCard(backup.id, toSession: "s1")
    let backedUp = await moment()
    try await send(sb, "s1", "备份报告")
    await nextMillisecond()
    _ = try await store.completeTask(backup.id)
    let afterward = await moment()
    try await say(sb, "s1", [("备份好了，共 3 张表", backedUp), ("顺手说一句闲话", afterward)])
    try await store.linkCard(cutover.id, toSession: "s2")
    let long = "开头\n" + String(repeating: "流", count: 5000) + "\n结尾"
    try await say(sb, "s2", [("切了一半", await moment()), (long, await moment())])
    let requests = try await store.deliveryRequests()

    let peek = try await sb.object("task", "peek", String(backup.id.uuidString.prefix(8)))
    #expect((peek["task"] as? [String: Any])?.string("id") == task.id.uuidString.lowercased())
    let steps = try array(peek["steps"] as Any)
    #expect(steps.map { $0.string("title") } == ["备份数据库", "切流量"] && steps.map { $0.string("status") } == ["done", "inProgress"])
    let sessions = steps.compactMap { $0["session"] as? [String: Any] }
    #expect(sessions.map { $0.string("title") } == ["备份", "切流量"] && sessions.map { $0.string("agent") } == ["claude", "codex"])
    #expect(sessions.map { $0.string("state") } == ["settled", "thinking"])
    let replies = steps.compactMap { $0["reply"] as? [String: Any] }
    #expect(replies.first?.string("text") == "备份好了，共 3 张表" && replies.first?["cut"] as? Int == 0)
    let cutText = try #require(replies.last?.string("text"))
    #expect(cutText.hasPrefix("开头") && cutText.hasSuffix("结尾") && replies.last?["cut"] as? Int == long.count - 4000)
    let previews = try array(steps[0]["previews"] as Any)
    #expect(previews.map { $0.string("title") } == ["备份报告"] && previews[0].string("kind") == "markdown")
    #expect(try previews[0].string("path").map { try String(contentsOfFile: $0, encoding: .utf8) } == "# 备份报告")
    #expect(try array(steps[1]["previews"] as Any).isEmpty)
    let help = await sb.run("task", "peek", "--help").out
    func documented(_ type: String) throws -> Set<String> {
      let start = try #require(help.range(of: "\(type) {"))
      return Set(help[start.upperBound...].prefix { $0 != "}" }.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
    }
    #expect(try documented("TaskPeek") == Set(peek.keys) && documented("Step") == Set(steps[0].keys))
    #expect(try documented("Session") == Set(sessions[0].keys) && documented("Reply") == Set(replies[0].keys) && documented("Preview") == Set(previews[0].keys))

    let text = await sb.run("task", "peek", task.id.uuidString)
    #expect(text.code == 0 && text.out.contains("[x] \(backup.id.shortID)  备份数据库") && text.out.contains("session \"切流量\" · Codex · thinking"))
    #expect(text.out.contains("    备份好了，共 3 张表") && !text.out.contains("顺手说一句闲话") && text.out.contains("characters cut from the middle"))
    #expect(text.out.contains("\"备份报告\" markdown"))

    let own = try await sb.jsonValue(["task", "peek"], environment: ["PI_SESSION_ID": "s2"]) as? [String: Any]
    #expect((own?["task"] as? [String: Any])?.string("id") == task.id.uuidString.lowercased())
    let stray = await sb.run("task", "peek", environment: ["PI_SESSION_ID": "s3"])
    #expect(stray.code == 2 && stray.err.contains("isn't on any task"))
    let outside = await sb.run("task", "peek")
    #expect(outside.code == 2 && outside.err.contains("PI_SESSION_ID"))

    #expect(try await store.deliveryRequests() == requests)
    #expect(try await store.card(cutover.id)?.status == .inProgress)
    #expect(try await store.sessionState("s2")?.state == .known(.thinking))
  }

  @Test func aSessionThatDidTwoStepsHasEachReplyAndFileUnderItsOwnStep() async throws {
    let sb = try Fixture()
    let store = sb.store
    let task = try await store.createTask("逐页查死链")
    let home = try await store.createTask("查首页", under: task.id), pricing = try await store.createTask("查价格页", under: task.id)
    try await StateRecorder(store: store, hostID: "mac").update(sessionID: "s1", state: .thinking, title: "查死链", agent: .pi)
    try await store.linkCard(home.id, toSession: "s1")
    let first = await moment()
    try await send(sb, "s1", "首页死链")
    await nextMillisecond()
    _ = try await store.completeTask(home.id)
    try await store.linkCard(pricing.id, toSession: "s1")
    try await say(sb, "s1", [("首页 3 个死链", first)])
    let fresh = try array(try await sb.object("task", "peek", task.id.uuidString)["steps"] as Any)
    #expect((fresh[0]["reply"] as? [String: Any])?.string("text") == "首页 3 个死链" && fresh[1]["reply"] is NSNull)
    #expect((await sb.run("task", "peek", task.id.uuidString)).out.hasSuffix("\n  no reply yet\n"))
    let second = await moment()
    try await send(sb, "s1", "价格页死链")
    try await say(sb, "s1", [("首页 3 个死链", first), ("价格页查到一半", second)])

    let steps = try array(try await sb.object("task", "peek", task.id.uuidString)["steps"] as Any)
    #expect(steps.map { ($0["reply"] as? [String: Any])?.string("text") } == ["首页 3 个死链", "价格页查到一半"])
    #expect(try steps.map { try array($0["previews"] as Any).compactMap { $0.string("title") } } == [["首页死链"], ["价格页死链"]])
    #expect(steps.map { ($0["session"] as? [String: Any])?.string("id") } == ["s1", "s1"])
    let own = try await sb.jsonValue(["task", "peek"], environment: ["PI_SESSION_ID": "s1"]) as? [String: Any]
    #expect((own?["task"] as? [String: Any])?.string("id") == task.id.uuidString.lowercased())
  }

  @Test func aTaskWithoutSubtasksIsItsOwnSingleStep() async throws {
    let sb = try Fixture()
    let task = try await sb.store.createTask("一步")
    let steps = try array(try await sb.object("task", "peek", task.id.uuidString)["steps"] as Any)
    #expect(steps.count == 1 && steps[0].string("id") == task.id.uuidString.lowercased())
    #expect(steps[0]["session"] is NSNull && steps[0]["reply"] is NSNull)
    #expect((await sb.run("task", "peek", task.id.uuidString)).out.hasSuffix("\n  no session\n"))
  }
}
#endif
