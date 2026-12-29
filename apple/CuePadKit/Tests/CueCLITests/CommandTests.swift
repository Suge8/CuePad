#if os(macOS)
import CueStore
import Foundation
import Testing

@testable import CueCLI

@Suite struct ProjectAndCardTests {
  @Test func projectListReportsProjectsInOrderWithCounts() async throws {
    let sb = try Fixture()
    let alpha = try await sb.project("Alpha")
    _ = try await sb.project("Beta")
    _ = try await sb.store.createCard(in: alpha.id, body: "x")
    try await sb.store.updateProject(alpha.id) { $0.isPinned = true }

    let projects = try array(try await sb.json("project", "list"))
    #expect(projects.compactMap { $0.string("name") } == ["Alpha", "Beta", "默认"])
    #expect(projects[0].string("id") == alpha.id.uuidString.lowercased())
    #expect(projects[0]["cardCount"] as? Int == 1)
    #expect(projects[1]["cardCount"] as? Int == 0)
    #expect(projects[0]["intro"] is NSNull)

    let text = await sb.run("project", "list")
    #expect(text.code == 0)
    #expect(text.out.contains("Alpha") && text.out.contains("Beta"))
  }

  @Test func cardBodyRoundTripsVerbatimThroughStdinAndArgument() async throws {
    let sb = try Fixture()
    _ = try await sb.project("Alpha")
    let body = "第一段  \n---\n![](cuepad://file/\(String(repeating: "a", count: 64)))\n\n结尾\n"

    let added = try await sb.object("card", "add", "--project", "alpha", stdin: body)
    let id = try #require(added.string("id"))
    #expect(added.string("project") == "Alpha")
    #expect(added.string("body") == body)

    let shown = await sb.run("card", "show", String(id.prefix(8)), "--body")
    #expect(shown.out == body)

    let edited = try await sb.object("card", "edit", id, "--body", "- 新正文")
    #expect(edited.string("body") == "- 新正文")
    #expect(try await sb.store.card(UUID(uuidString: id)!)?.body == "- 新正文")
  }

  @Test(arguments: [["CUEPAD_SESSION_ID": "s1"], [:]])
  func 会话或终端读过之后用户又改了_整份替换不盖掉_交回现在的字(session: [String: String]) async throws {
    let sb = try Fixture()
    let card = try await sb.store.createCard(body: "第一版"), id = card.id.uuidString
    _ = await sb.run("card", "show", id, environment: session)
    try await sb.store.updateCard(card.id) { $0.body = "第一版，用户补了一句" }

    let refused = await sb.run("card", "edit", id, "--body", "会话的第二版", environment: session)
    #expect(refused.code == 1 && refused.err.contains("第一版，用户补了一句"))
    #expect(try await sb.store.card(card.id)?.body == "第一版，用户补了一句")

    for text in ["会话的第二版，带上用户那句", "会话接着改"] {
      #expect(await sb.run("card", "edit", id, "--body", text, environment: session).code == 0)
      #expect(try await sb.store.card(card.id)?.body == text)
    }
  }

  @Test func cardReferencesResolveByUniquePrefix() async throws {
    let sb = try Fixture()
    let first = try await sb.store.createCard(body: "一号")
    let second = try await sb.store.createCard(body: "二号")
    let trashed = try await sb.store.createCard(body: "已删")
    try sb.assignID(first.id, "abcd1111-0000-4000-8000-000000000001")
    try sb.assignID(second.id, "abcd2222-0000-4000-8000-000000000002")
    try sb.assignID(trashed.id, "beef3333-0000-4000-8000-000000000003")
    try await sb.store.trashCard(UUID(uuidString: "beef3333-0000-4000-8000-000000000003")!)

    #expect(try await sb.object("card", "show", "ABCD1").string("body") == "一号")
    #expect(try await sb.object("card", "show", "beef").string("body") == "已删")

    let shared = await sb.run("card", "show", "abcd")
    #expect(shared.code == 1 && shared.err.contains("matches 2 cards") && shared.err.contains("abcd1111") && shared.err.contains("abcd2222"))
    let short = await sb.run("card", "show", "abc")
    #expect(short.code == 1 && short.err.contains("no card"))
    let missing = await sb.run("card", "show", "ffff")
    #expect(missing.code == 1 && missing.err.contains("no card"))
  }

  @Test func cardMoveTrashRestore() async throws {
    let sb = try Fixture()
    let alpha = try await sb.project("Alpha")
    let beta = try await sb.project("Beta")
    let card = try await sb.store.createCard(in: alpha.id, body: "a")
    let id = card.id.uuidString

    let moved = try await sb.object("card", "move", id, "--project", "Beta")
    #expect(moved.string("projectId") == beta.id.uuidString.lowercased())
    let home = try await sb.object("card", "move", id, "--project", "默认")
    #expect(home.string("projectId") == Project.defaultID.uuidString.lowercased())

    let trashed = try await sb.object("card", "trash", id)
    #expect(trashed.string("deletedAt") != nil)
    #expect(try await sb.store.cards(in: Project.defaultID).isEmpty)
    let inTrash = try array(try await sb.json("card", "list", "--trash"))
    #expect(inTrash.compactMap { $0.string("id") } == [id.lowercased()])

    let restored = try await sb.object("card", "restore", id)
    #expect(restored["deletedAt"] is NSNull)
    #expect(try await sb.store.cards(in: Project.defaultID).map(\.id) == [card.id])
  }

  @Test func projectReferenceErrorsAreActionable() async throws {
    let sb = try Fixture()
    let first = try await sb.project("Dup")
    let second = try await sb.project("Dup")
    _ = try await sb.project("Solo")

    let ambiguous = await sb.run("card", "add", "--project", "dup", "--body", "x")
    #expect(ambiguous.code == 1 && ambiguous.out.isEmpty)
    #expect(ambiguous.err.contains(first.id.uuidString.lowercased()))
    #expect(ambiguous.err.contains(second.id.uuidString.lowercased()))

    let unknown = await sb.run("card", "add", "--project", "nope", "--body", "x")
    #expect(unknown.code == 1)
    #expect(unknown.err.contains("nope") && unknown.err.contains("Solo"))

    let json = await sb.run("card", "add", "--project", "nope", "--body", "x", "--json")
    let error = try #require(
      (JSONSerialization.jsonObject(with: Data(json.err.utf8)) as? [String: Any])?["error"] as? [String: Any])
    #expect(error.string("code") == "not_found")
    #expect(error.string("message")?.contains("nope") == true)
    #expect(try await sb.store.cards(in: Project.defaultID).isEmpty)

    try await sb.store.trashProject(first.id)
    let trashed = await sb.run("card", "add", "--project", first.id.uuidString, "--body", "x")
    #expect(trashed.code == 1)
    #expect(try await sb.store.cards(in: first.id).isEmpty)
  }

}

@Suite struct TaskTests {
  @Test func taskLifecycle() async throws {
    let sb = try Fixture()
    let alpha = try await sb.project("Alpha")

    let added = try await sb.object("task", "add", "写", "文档", "--project", "Alpha")
    let id = try #require(added.string("id"))
    #expect(added.string("body") == "写 文档" && added.string("kind") == "task")
    #expect(added.string("projectId") == alpha.id.uuidString.lowercased())
    #expect(added.string("status") == "todo")
    _ = try await sb.object("task", "add", "全局的")

    #expect(try array(try await sb.json("task", "list")).count == 2)

    #expect((await sb.run("task", "start", id)).code != 0, "没有会话可挂")
    try await StateRecorder(store: sb.store, hostID: "mac-a").update(sessionID: "mine", state: .thinking, title: "mine", projectID: alpha.id, hosted: true)
    let started = try await sb.object("task", "start", id, environment: ["CUEPAD_SESSION_ID": "mine"])
    #expect(started.string("status") == "inProgress" && started.string("startedAt") != nil)
    #expect(try array(try await sb.json("task", "list")).count == 2)

    try await sb.store.completeTask(UUID(uuidString: id)!)
    #expect(try array(try await sb.json("task", "list")).count == 1)
    #expect(try array(try await sb.json("task", "list", "--done")).compactMap { $0.string("id") } == [id])
    #expect(try array(try await sb.json("task", "list", "--all")).count == 2)
    #expect(try array(try await sb.json("task", "list", "--project", "Alpha")).isEmpty)

    let undone = try await sb.object("task", "undo", id)
    #expect(undone.string("status") == "todo" && undone["completedAt"] is NSNull && undone["startedAt"] is NSNull)

    let trashed = try await sb.object("card", "trash", id)
    #expect(trashed.string("id") == id && trashed["deletedAt"] != nil)
    #expect(try array(try await sb.json("task", "list", "--all")).count == 1)
  }

  @Test func bindExistingSession() async throws {
    let sb = try Fixture()
    let task = try await sb.store.createTask("关联已有会话")
    try await StateRecorder(store: sb.store, hostID: "mac-a").update(sessionID: "session-one", state: .thinking, title: "已有会话", hosted: true)
    let id = task.id.uuidString
    #expect((await sb.run("task", "bind", id, "session-one")).code == 0)
    let bound = try #require(try await sb.store.card(task.id))
    #expect(bound.piSessionID == "session-one" && bound.status == .inProgress)
    #expect((await sb.run("task", "bind", id, "session-one")).code == 0)
    #expect(try await sb.store.card(task.id)?.startedAt == bound.startedAt)
    #expect(try await sb.store.deliveryRequests().isEmpty, "不发正文，也不发改名：会话的名字在宿主下一轮开始时对齐")
    #expect((await sb.run("task", "unbind", id)).code == 0)
    let left = try #require(try await sb.store.card(task.id))
    #expect(left.piSessionID == nil && left.status == .todo, "没有 Agent 接手，却还在进行中")
    #expect((await sb.run("task", "unbind", UUID().uuidString)).code != 0)
    #expect((await sb.run("task", "bind", id, "missing-session")).code != 0)
  }

  @Test func startingAFinishedTaskFromASessionReopensIt() async throws {
    let sb = try Fixture()
    let recorder = StateRecorder(store: sb.store, hostID: "mac-a")
    for session in ["mine", "other"] { try await recorder.update(sessionID: session, state: .thinking, title: session, hosted: true) }
    let task = try await sb.store.createTask("修登录")
    let start = { try await sb.object("task", "start", task.id.uuidString, environment: ["CUEPAD_SESSION_ID": "mine"]) }

    for _ in ["claimed anew", "still linked to it"] {
      try await sb.store.completeTask(task.id)
      let started = try await start()
      #expect(started.string("status") == "inProgress" && started["completedAt"] is NSNull && started.string("sessionId") == "mine")
    }
    try await sb.store.setStatus(task.id, .todo)
    #expect(try await start().string("status") == "inProgress")

    try await sb.store.bindSession("other", to: task.id)
    try await sb.store.setStatus(task.id, .todo)
    let refused = await sb.run("task", "start", task.id.uuidString, environment: ["CUEPAD_SESSION_ID": "mine"])
    #expect(refused.code != 0 && refused.err.contains("belongs to session \"other\""), "\(refused)")
    #expect(try await sb.store.card(task.id)?.piSessionID == "other")
  }

  @Test func addSubtaskUnderAParent() async throws {
    let sb = try Fixture()
    let alpha = try await sb.project("Alpha")
    let parent = try await sb.store.createTask("上线", in: alpha.id)

    let child = try await sb.object("task", "add", "备份", "--parent", String(parent.id.uuidString.lowercased().prefix(8)))
    #expect(child.string("parentId") == parent.id.uuidString.lowercased())
    #expect(child.string("projectId") == alpha.id.uuidString.lowercased())

    let conflicting = await sb.run("task", "add", "x", "--parent", parent.id.uuidString, "--project", "Alpha")
    #expect(conflicting.code == 2)
  }

}

@Suite struct SearchAndConflictTests {
  @Test func searchMatchesAllTermsAndAppliesFilters() async throws {
    let sb = try Fixture()
    let alpha = try await sb.project("Alpha")
    let beta = try await sb.project("Beta")
    let hit = try await sb.store.createCard(in: alpha.id, body: "部署 脚本 说明")
    _ = try await sb.store.createCard(in: alpha.id, body: "部署 only")
    let other = try await sb.store.createCard(in: beta.id, body: "部署 脚本 [方案.pdf](cuepad://file/\(String(repeating: "b", count: 64)).pdf)")
    _ = try await sb.store.recordSend("x", to: SendTarget(kind: .piSession, name: "atlas", ref: "s1"), card: other.id)

    func search(_ args: [String]) async throws -> [String: Any] {
      try #require(try await sb.jsonValue(["search"] + args) as? [String: Any])
    }
    func cardIDs(_ result: [String: Any]) throws -> Set<String> {
      Set(try array(result["cards"] as Any).compactMap { $0.string("id") })
    }
    let hitID = hit.id.uuidString.lowercased()
    let otherID = other.id.uuidString.lowercased()

    let both = try await search(["脚本", "部署"])
    #expect(try cardIDs(both) == [hitID, otherID])
    #expect(both["total"] as? Int == 2)
    #expect(try cardIDs(try await search(["部署", "--project", "alpha", "--limit", "1"])).count == 1)
    #expect(try cardIDs(try await search(["脚本", "--project", "Alpha"])) == [hitID])
    #expect(try cardIDs(try await search(["脚本", "--attachments"])) == [otherID])
    #expect(try cardIDs(try await search(["脚本", "--no-attachments"])) == [hitID])
    #expect(try cardIDs(try await search(["脚本", "--unsent"])) == [hitID])
    #expect(try cardIDs(try await search(["脚本", "--sent"])) == [otherID])
    #expect(try cardIDs(try await search(["--to", "atlas"])) == [otherID])
    #expect(try cardIDs(try await search(["--to", "review"])).isEmpty)
    #expect(try cardIDs(try await search(["脚本", "--days", "1"])) == [hitID, otherID])
    let named = try await search(["Alph"])
    #expect(try array(named["projects"] as Any).compactMap { $0.string("name") } == ["Alpha"])
  }

  @Test func conflictsListAndResolve() async throws {
    let sb = try Fixture()
    let original = try await sb.store.createCard(body: "新版本")
    let copy = try await sb.store.createCard(body: "旧版本")
    try sb.markConflict(copy: copy.id, of: original.id)

    let listed = try array(try await sb.json("conflicts", "list"))
    #expect(listed.count == 1)
    #expect((listed[0]["original"] as? [String: Any])?.string("body") == "新版本")
    #expect((listed[0]["copy"] as? [String: Any])?.string("id") == copy.id.uuidString.lowercased())

    let resolved = try await sb.object("conflicts", "resolve", copy.id.uuidString, "--keep", "copy")
    #expect(resolved.string("kept") == "copy")
    #expect((resolved["card"] as? [String: Any])?.string("body") == "旧版本")
    #expect(try await sb.store.card(original.id)?.body == "旧版本")
    #expect(try await sb.store.card(copy.id) == nil)
    #expect(try array(try await sb.json("conflicts", "list")).isEmpty)

    let notCopy = await sb.run("conflicts", "resolve", original.id.uuidString, "--keep", "original")
    #expect(notCopy.code == 1)
    let noChoice = await sb.run("conflicts", "resolve", copy.id.uuidString)
    #expect(noChoice.code == 2 && noChoice.err.contains("--keep"))
  }
}

@Suite struct HelpTests {
  @Test func everyCommandIsReachableFromRootAndItsOwnHelp() async throws {
    let sb = try Fixture()
    let root = await sb.run("--help").out
    let commands = try #require(root.split(separator: "\n").first { $0.hasPrefix("Commands: ") })
    let names = commands.dropFirst("Commands: ".count).prefix { $0 != ";" }.split(separator: ", ").map(String.init)
    #expect(Set(names) == ["project", "card", "task", "search", "show", "cue", "call", "live", "conflicts"])
    for command in Command.all {
      let noun = command.path[0]
      if command.path.count == 2 {
        #expect((await sb.run(noun, "--help")).out.contains(command.name), "\(noun) --help 没列出 \(command.name)")
      }
      let own = await sb.call(command.path + ["--help"])
      #expect(own.code == 0 && own.out.contains("cuepad \(command.name)"), "\(command.name) --help")
    }
  }

  @Test func outputFieldsFollowTheCLIContract() async throws {
    let sb = try Fixture()
    let project = try await sb.project("Alpha")
    let card = try await sb.store.createCard(in: project.id, body: "x")
    let task = try await sb.store.createTask("t", in: project.id)
    let copy = try await sb.store.createCard(body: "旧")
    try sb.markConflict(copy: copy.id, of: card.id)

    let projectFields: Set<String> = ["id", "name", "intro", "icon", "color", "pinned", "directory", "cardCount", "createdAt", "modifiedAt"]
    let cardFields: Set<String> = ["id", "kind", "status", "projectId", "project", "parentId", "folderId", "folder", "body", "pinned", "conflictOf", "startedAt", "completedAt", "archivedAt", "deletedAt", "createdAt", "modifiedAt", "sessionId", "session"]
    let searchFields: Set<String> = ["total", "projects", "cards"]
    let conflictFields: Set<String> = ["original", "copy"]
    func documentedFields(_ command: [String], type: String) async throws -> Set<String> {
      let help = await sb.call(command + ["--help"])
      #expect(help.code == 0)
      let start = try #require(help.out.range(of: "\(type) {"))
      return Set(help.out[start.upperBound...].prefix { $0 != "}" }.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
    }
    #expect(try await documentedFields(["project", "list"], type: "Project") == projectFields)
    #expect(try await documentedFields(["card", "show"], type: "Card") == cardFields)
    #expect(try await documentedFields(["task", "start"], type: "Card") == cardFields)
    #expect(try await documentedFields(["search"], type: "Search") == searchFields)
    #expect(try await documentedFields(["conflicts", "list"], type: "Conflict") == conflictFields)
    let projects = try array(try await sb.json("project", "list"))
    #expect(Set(projects[0].keys) == projectFields)
    #expect(Set(try await sb.object("card", "show", card.id.uuidString).keys) == cardFields)
    #expect(Set(try await sb.object("task", "undo", task.id.uuidString).keys) == cardFields)
    #expect(Set(try await sb.object("search", "x").keys) == searchFields)
    let conflicts = try array(try await sb.json("conflicts", "list"))
    #expect(Set(conflicts[0].keys) == conflictFields)
  }

  @Test(arguments: [["nope"], ["card", "nope"], ["card", "show"], ["card", "list", "--bogus"], ["card", "add", "--body"]])
  func usageErrorsExitTwoWithPointerToHelp(arguments: [String]) async throws {
    let result = await (try Fixture()).call(arguments)
    #expect(result.code == 2 && result.out.isEmpty && result.err.contains("--help"), "\(result)")
  }
}
#endif
