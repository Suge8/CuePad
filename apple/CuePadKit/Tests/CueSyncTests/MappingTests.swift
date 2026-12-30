import CloudKit
import CueStore
import Foundation
import Testing

@testable import CueSync

@Suite struct MappingTests {
  let rig = try! Rig()
  var store: CueStore { rig.store }

  private func populate() async throws -> (card: Card, hash: String) {
    let hash = try store.files.store(pngData(width: 2, height: 2))
    let project = try await store.createProject(name: "P", color: "#111")
    let card = try await store.createCard(in: project.id, body: "hello ![](cuepad://file/\(hash))")
    try await store.updateCard(card.id) {
      $0.isPinned = true
      $0.variableValues = ["k": "v"]
    }
    try await store.recordSend("x", to: SendTarget(kind: .piSession, name: "n", ref: "r"), card: card.id)
    try await StateRecorder(store: store, hostID: "mac").update(
      sessionID: "s1", state: .waitingForUser, detail: "确认？", title: "t", directory: "/work/p", projectID: project.id,
      context: ContextUsage(tokens: 1_000, window: 200_000, compactAt: 180_000), commands: [SlashCommand(name: "compact", summary: "压缩", source: .known(.builtin))])
    try await store.requestDelivery("deliver me", to: SendTarget(kind: .piSession, name: "n", ref: "r"), on: "mac", card: card.id)
    try await store.setDirectory("/work/p", for: project.id)
    try await store.publishDirectoryBindings(host: "mac")
    try await store.writeTranscript(SessionTranscript(
      sessionID: "s1",
      messages: [
        ChatMessage(sessionID: "s1", entryID: "e1", seq: 1, role: .user, text: "修好登录", at: .now),
        ChatMessage(sessionID: "s1", entryID: "answer/1", seq: 1, role: .answer, text: "覆盖", at: .now, question: "要覆盖 public/feed.xml 吗？"),
      ],
      recap: Recap(pendingPrompt: "修好登录")))
    let page = rig.fixture.directory.appending(path: "demo.html")
    try Data("<h1>登录页</h1>".utf8).write(to: page)
    let shot = page.deletingLastPathComponent().appending(path: "shot.png")
    try pngData(width: 40, height: 20).write(to: shot)
    try await store.seedAnswer("s1", showing: [(page, "登录页"), (shot, "首屏")])
    try await store.recordQuota(
      QuotaReport(provider: "anthropic", windows: [QuotaWindow(seconds: 18_000, used: 0.2, resetsAt: .now)], complete: true,
        account: ModelAccount(kind: .oauth, scope: "mapping-account")), host: "mac")
    try await store.addCueMessage(.cue, text: "1.4 打好了，装机验一下", urgent: true, task: card.id)
    try await store.noteCueLine("发布前先跑检查", source: .you, remindAt: .now.addingTimeInterval(60))
    try await store.updateCueProfile { $0.hostID = "mac" }
    try await store.setCueState(.tool, detail: "建任务 · 修好登录页")
    try await store.mark(.cueRead)
    try await store.recordMacPresence(host: "mac") { true }
    let place = FolderPlace(project: project.id, host: "mac")
    try await store.recordViewing(device: "phone", sessionIDs: ["s1", "s2"], cue: false, folder: FolderSight(place, path: "a.png"))
    let readme = (file: FolderFile(path: "README.md", kind: .text, bytes: 6), body: Data("你好".utf8))
    _ = try await store.recordFolder(FolderCopy(place, top: FolderPack.build([readme]), originals: [FolderOriginal(path: "a.png", stamp: 1, key: hash)]))
    try await store.noteFolder(place, failure: "文件夹「p」不存在")
    try await store.recordTokens([TokenFile(path: "s1.jsonl", agent: .pi, days: [TokenDay(.now): TokenCount(fresh: 1, cached: 2, output: 3)], whole: true)], host: "mac")
    try await store.recordActivityDestination(device: "phone", activityID: "activity", token: "private-push-token", environment: "production", startedAt: .now)
    try await store.recordMacAgents(host: "mac", name: "工作室", [MacAgent(kind: .pi, model: nil, models: [])], problems: [MacAgentProblem(kind: .codex, reason: .notLoggedIn)])
    let skill = "---\nname: pr\ndescription: 写 PR\n---\n"
    try await store.recordAgentLibrary(
      AgentLibrary(
        hostID: "mac", home: "/Users/me", skills: [LibrarySkill(
          name: "pr", scope: .global, group: "", path: "/Users/me/.agents/skills/pr", description: "写 PR", hash: LibraryEdit.base(of: skill))],
        instructions: [LibraryInstruction(kind: .global, path: "/Users/me/.config/agents/AGENTS.md", hash: LibraryEdit.base(of: "规则"), modifiedAt: .now)],
        tidies: [LibraryTidy(id: "empty", kind: .empty(["/Users/me/.codex/skills/x"]))], modifiedAt: .now),
      texts: ["/Users/me/.agents/skills/pr/SKILL.md": skill, "/Users/me/.config/agents/AGENTS.md": "规则"])
    return (card, hash)
  }

  @Test func everySyncedTableRoundTripsThroughCKRecord() async throws {
    _ = try await populate()
    let keys = try await store.pendingSync().saves
    #expect(Set(keys.map(\.table)) == Set(Table.synced))

    for key in keys {
      let row = try #require(try await store.syncRow(recordName: key.id))
      let record = RecordMapper.record(from: row, zoneID: testZone)
      #expect(record.recordType == key.table.rawValue)
      #expect(record.recordID.recordName == key.id)
      #expect(record.recordID.zoneID == testZone)
      #expect(RecordMapper.row(from: record) == row)
    }
  }

  @Test func userContentIsEncryptedAndStructureIsPlain() async throws {
    let (card, _) = try await populate()
    let row = try #require(try await store.syncRow(recordName: card.id.uuidString.lowercased()))
    let record = RecordMapper.record(from: row, zoneID: testZone)

    #expect(record.encryptedValues["body"] as? String == card.body)
    #expect(record["body"] == nil)
    #expect(record.encryptedValues["variableValues"] as? String != nil)
    #expect(record["sortKey"] as? String == card.sortKey)
    #expect(record["modifiedAt"] as? Int64 != nil && record.encryptedValues["modifiedAt"] == nil)

    let destination = ActivityDestination.recordID(device: "phone").uuidString.lowercased()
    let push = RecordMapper.record(from: try #require(try await store.syncRow(recordName: destination)), zoneID: testZone)
    #expect(push.encryptedValues["token"] as? String == "private-push-token" && push["token"] == nil)

    let names = ["projects": "name", "sendRecords": "content", "folderCopies": "top"]
    let answer = ChatMessage.recordID(sessionID: "s1", entryID: "answer/1").uuidString.lowercased()
    let asked = RecordMapper.record(from: try #require(try await store.syncRow(recordName: answer)), zoneID: testZone)
    #expect(asked.encryptedValues["question"] as? String == "要覆盖 public/feed.xml 吗？" && asked["question"] == nil)
    for key in try await store.pendingSync().saves {
      guard let field = names[key.table.rawValue] else { continue }
      let other = RecordMapper.record(from: try #require(try await store.syncRow(recordName: key.id)), zoneID: testZone)
      #expect(other.encryptedValues[field] != nil && other[field] == nil)
    }
  }

  @Test func unknownEnumValuesAreKeptVerbatimNotCoercedToKnownOnes() async throws {
    let send = remoteRecord(.sendRecords, sendFields(kind: "carrierPigeon", modifiedAt: 5_000))

    try await rig.coordinator.pulled([send], [])

    #expect(try RawDB(rig.fixture.url).rows("SELECT targetKind FROM sendRecords") == [["carrierPigeon"]])
    let pushedSend = try #require(try await rig.coordinator.record(for: send.recordID))
    #expect(pushedSend["targetKind"] as? String == "carrierPigeon")
  }

  /// 新版写来的跳过、说一声；早已下线的类型在 iCloud 里还留着旧记录，更新了也补不上，跳过就是
  @Test func unknownRecordTypesAreSkippedAndReported() async throws {
    let records = ["widgets", "tasks"].map { CKRecord(recordType: $0, recordID: CKRecord.ID(recordName: UUID().uuidString.lowercased(), zoneID: testZone)) }

    try await rig.coordinator.pulled(records, records.map { ($0.recordID, $0.recordType) })

    #expect(try RawDB(rig.fixture.url).count("syncRecords") == 0)
    let issues = await rig.coordinator.issues
    #expect(issues.map(\.problem) == [.unknownType] && issues.map(\.recordType) == ["widgets"])
  }
}
