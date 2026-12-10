import CueStore
import Foundation
import Testing

@Suite struct SearchTests {
  let fixture = try! Fixture()
  var store: CueStore { fixture.store }

  private func setModified(_ card: Card, _ seconds: Int) throws {
    try RawDB(fixture.url).exec("UPDATE cards SET modifiedAt = \(seconds * 1000) WHERE id = '\(card.id.uuidString.lowercased())'")
  }

  @Test func indexFollowsEditsPurgesAndTrashAndMatchesWildcardsLiterally() async throws {
    let card = try await store.createCard(body: "alpha")
    try await store.updateCard(card.id) { $0.body = "bravo" }
    #expect(try await store.search("alpha").cards.isEmpty)
    #expect(try await store.search("bravo").cards.map(\.id) == [card.id])
    try await store.purgeCard(card.id)
    #expect(try await store.search("bravo").cards.isEmpty)

    let p = try await store.createProject(name: "P", color: "#111")
    let inProject = try await store.createCard(in: p.id, body: "needle in project")
    let alone = try await store.createCard(body: "needle alone")
    try await store.trashCard(alone.id)
    try await store.trashProject(p.id)
    #expect(try await store.search("needle").cards.isEmpty)
    #expect(Set(try await store.search(SearchQuery(text: "needle", inTrash: true)).cards.map(\.id)) == [inProject.id, alone.id])

    _ = try await store.createCard(body: "1000 items")
    let percent = try await store.createCard(body: "达成 100% 完成")
    #expect(try await store.search("100%").cards.map(\.id) == [percent.id])
  }

  @Test func projectFilterAppliesBeforeThePageLimitAndPagesCoverEveryMatchOnce() async throws {
    let p = try await store.createProject(name: "P", color: "#111")
    let q = try await store.createProject(name: "Q", color: "#222")
    for index in 0..<25 { _ = try await store.createCard(in: q.id, body: "needle \(index)") }
    let wanted = try await store.createCard(in: p.id, body: "needle wanted")
    try setModified(wanted, 0)
    let hit = try await store.search(SearchQuery(text: "needle", projects: [p.id]), limit: 20)
    #expect(hit.cards.map(\.id) == [wanted.id] && hit.totalCards == 1)

    var made: [Card] = []
    for index in 0..<5 {
      let card = try await store.createCard(in: p.id, body: "note \(index)")
      try setModified(card, 100 + index)
      made.append(card)
    }
    var seen: [UUID] = []
    for offset in stride(from: 0, to: 6, by: 2) {
      let page = try await store.search(SearchQuery(text: "note"), limit: 2, offset: offset)
      #expect(page.totalCards == 5)
      seen += page.cards.map(\.id)
    }
    #expect(seen == made.reversed().map(\.id))
  }

  /// 中文最常见的是一两个字的查询：索引是 trigram，三字以下不走索引，但 LIKE 照样匹配（会话、灵感、任务、项目四类都搜得到）。
  @Test func oneOrTwoChineseCharactersFindSessionsCardsAndProjects() async throws {
    let project = try await store.createProject(name: "预发", color: "#111")
    let task = try await store.createTask("部署到预发环境")
    let idea = try await store.createCard(body: "回头把部署脚本拆开")
    try await StateRecorder(store: store, hostID: "mac").update(sessionID: "deploy", state: .settled, title: "部署到预发环境")
    try await StateRecorder(store: store, hostID: "mac").update(sessionID: "fix", state: .settled, title: "fix")
    try await store.writeTranscript(SessionTranscript(sessionID: "fix", messages: [], recap: Recap(lastPrompt: "先修复登录再部署")))

    #expect(Set(try await store.search("部署").cards.map(\.id)) == [task.id, idea.id])
    #expect(try await store.search("预发").projects.map(\.id) == [project.id])
    #expect(Set(try await store.sessionPage(SessionQuery(text: "部署")).items.map(\.state.sessionID)) == ["deploy", "fix"])
    #expect(try await store.sessionPage(SessionQuery(text: "修")).items.map(\.state.sessionID) == ["fix"])
  }
}
