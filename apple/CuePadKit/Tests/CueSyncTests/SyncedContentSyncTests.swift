@testable import CueStore
import Foundation
import Testing

@testable import CueSync

/// 服务器上那一版的内容（第 111 步的两列 `syncedBody`、`syncedPinned`，只在本机、不同步）：拉到一版、推上去被收下时换成那一版，推送失败不动；
/// 升级时当场填上推出去之后没再改过的卡，有待推改动的留空、按整条记录认。"改过内容没有"（`contentChangedHere`）拿它比。
/// 审查 review-sync 第九轮、第十轮的用例：去掉任何一处更新，对应那条红。
@Suite struct SyncedContentSyncTests {
  let devices = try! HostAndPhone()
  var mac: Rig { devices.mac }
  var phone: Rig { devices.phone }

  /// 卡在升到第 111 步之前就同步过：后面每一步加了什么，从最后一步起倒着撤掉，退回第 110 版，重开库，升级照真的那样跑一遍。
  private func upgradedFrom110(_ rigs: [Rig]) throws {
    let undo = Schema.upgrades[(110 - Schema.baseVersion)...].reversed().flatMap { step -> [String] in
      step.matches(of: /CREATE (TABLE|INDEX|TRIGGER) (\w+)/).reversed().map { "DROP \($0.1) \($0.2);" }
        + step.matches(of: /ALTER TABLE (\w+) ADD COLUMN (\w+)/).map { "ALTER TABLE \($0.1) DROP COLUMN \($0.2);" }
        + step.matches(of: /ALTER TABLE (\w+) DROP COLUMN (\w+)/).map { "ALTER TABLE \($0.1) ADD COLUMN \($0.2) TEXT;" }
        + step.matches(of: /DROP TABLE (\w+)/).map { "CREATE TABLE \($0.1) (gone);" }
        + step.matches(of: /DROP INDEX (\w+)/).map { "CREATE INDEX \($0.1) ON cards(id);" }
        + step.matches(of: /DROP TRIGGER (\w+)/).map { "CREATE TRIGGER \($0.1) AFTER DELETE ON cards BEGIN SELECT 1; END;" }
    }
    for rig in rigs {
      try RawDB(rig.fixture.url).exec(undo.joined() + "PRAGMA user_version = 110;")
      _ = try Fixture(directory: rig.fixture.directory, host: nil)
    }
  }

  /// 审查 review-sync 第九轮发现 1：CardContentSyncTests 里"另一台离线时只调过它的顺序"那两条，在升级前就同步过的卡上（两台都已升级，卡是升级前同步的）。原来第 111 步加的那一列对已有记录全是空的，
  /// 空的时候退回按整条记录认，删掉的任务照旧带着旧名字回来；真实库里每一张卡都是这样。现在第 111 步当场把推出去之后没再改过的卡填上。
  @Test func 升级前同步过的卡_清空标题再删掉_另一台只调过顺序_手机先拉_删掉的任务不复活() async throws {
    let task = try await mac.store.createTask("草稿")
    let other = try await mac.store.createTask("别的")
    try await devices.sync()
    try upgradedFrom110([mac, phone])

    try await phone.store.moveCard(task.id, to: .top(project: task.projectID), after: other.id)
    await nextMillisecond()
    try await mac.store.updateCard(task.id) { $0.body = "" }
    try await mac.store.trashCard(task.id)
    try await devices.push(mac)
    try await devices.pull(phone)
    try await devices.sync()

    for (name, rig) in [("mac", mac), ("phone", phone)] {
      let card = try await rig.store.card(task.id)
      #expect(card?.deletedAt != nil, "\(name)：删掉的任务回来了：\(String(describing: card?.body))")
    }
  }

  /// 同上，手机的顺序先到服务器。
  @Test func 升级前同步过的卡_清空标题再删掉_另一台只调过顺序_顺序先到服务器_删掉的任务不复活() async throws {
    let task = try await mac.store.createTask("草稿")
    let other = try await mac.store.createTask("别的")
    try await devices.sync()
    try upgradedFrom110([mac, phone])

    try await phone.store.moveCard(task.id, to: .top(project: task.projectID), after: other.id)
    try await devices.push(phone)
    await nextMillisecond()
    try await mac.store.updateCard(task.id) { $0.body = "" }
    try await mac.store.trashCard(task.id)
    try await devices.sync()

    for (name, rig) in [("mac", mac), ("phone", phone)] {
      let card = try await rig.store.card(task.id)
      #expect(card?.deletedAt != nil, "\(name)：删掉的任务回来了：\(String(describing: card?.body))")
    }
  }

  /// 手机改了名、推送失败（没网），Mac 清空标题再删掉，手机先拉：那两列在推送失败时不动，手机的改名照算"改过内容"，留着。
  @Test func 手机改名推送失败_Mac清空标题再删掉_手机先拉_改的名字留着() async throws {
    let task = try await mac.store.createTask("草稿")
    try await devices.sync()
    try await phone.store.updateCard(task.id) { $0.body = "终稿" }
    await devices.cloud.setUploadsFail(true)
    try await devices.push(phone)
    await devices.cloud.setUploadsFail(false)
    await nextMillisecond()
    try await mac.store.updateCard(task.id) { $0.body = "" }
    try await mac.store.trashCard(task.id)
    try await devices.push(mac)
    try await devices.pull(phone)
    try await devices.sync()
    for (name, rig) in [("mac", mac), ("phone", phone)] {
      let card = try await rig.store.card(task.id)
      #expect(card?.body == "终稿" && card?.deletedAt == nil, "\(name)：\(String(describing: card))")
    }
  }

  /// 手机拉到过 Mac 的改名（那两列跟着换成拉到的那一版），之后只调顺序；Mac 清空标题再删掉，手机先拉：删除赢。
  @Test func 手机拉到过Mac的改名_之后只调顺序_Mac清空标题再删掉_手机先拉_删掉的不复活() async throws {
    let task = try await mac.store.createTask("草稿")
    let other = try await mac.store.createTask("别的")
    try await devices.sync()
    try await mac.store.updateCard(task.id) { $0.body = "终稿" }
    try await devices.sync()
    try await phone.store.moveCard(task.id, to: .top(project: task.projectID), after: other.id)
    await nextMillisecond()
    try await mac.store.updateCard(task.id) { $0.body = "" }
    try await mac.store.trashCard(task.id)
    try await devices.push(mac)
    try await devices.pull(phone)
    try await devices.sync()
    for (name, rig) in [("mac", mac), ("phone", phone)] {
      let card = try await rig.store.card(task.id)
      #expect(card?.deletedAt != nil, "\(name)：删掉的任务回来了：\(String(describing: card?.body))")
    }
  }

  /// 手机改了名、推上去被收下（那两列换成推出的那一版），之后只调顺序；Mac 拉到改名后清空标题再删掉，手机先拉：删除赢。
  @Test func 手机改名推出去之后只调顺序_Mac清空标题再删掉_手机先拉_删掉的不复活() async throws {
    let task = try await mac.store.createTask("草稿")
    let other = try await mac.store.createTask("别的")
    try await devices.sync()
    try await phone.store.updateCard(task.id) { $0.body = "终稿" }
    try await devices.push(phone)
    try await devices.pull(mac)
    try await phone.store.moveCard(task.id, to: .top(project: task.projectID), after: other.id)
    await nextMillisecond()
    try await mac.store.updateCard(task.id) { $0.body = "" }
    try await mac.store.trashCard(task.id)
    try await devices.push(mac)
    try await devices.pull(phone)
    try await devices.sync()
    for (name, rig) in [("mac", mac), ("phone", phone)] {
      let card = try await rig.store.card(task.id)
      #expect(card?.deletedAt != nil, "\(name)：删掉的任务回来了：\(String(describing: card?.body))")
    }
  }

  /// 升级那一刻手机上有没推出去的改名（第 111 步留空、照旧按整条记录认）：Mac 清空标题再删掉，手机先拉，改的名字留着。
  @Test func 升级那一刻手机有没推出去的改名_Mac清空标题再删掉_手机先拉_改的名字留着() async throws {
    let task = try await mac.store.createTask("草稿")
    try await devices.sync()
    try await phone.store.updateCard(task.id) { $0.body = "终稿" }
    try upgradedFrom110([mac, phone])
    let left = try RawDB(phone.fixture.url).rows("SELECT quote(syncedBody) FROM syncRecords WHERE recordName = '\(task.id.uuidString.lowercased())'")
    #expect(left == [["NULL"]], "升级时有待推改动的那条：\(left)")
    await nextMillisecond()
    try await mac.store.updateCard(task.id) { $0.body = "" }
    try await mac.store.trashCard(task.id)
    try await devices.push(mac)
    try await devices.pull(phone)
    try await devices.sync()
    for (name, rig) in [("mac", mac), ("phone", phone)] {
      let card = try await rig.store.card(task.id)
      #expect(card?.body == "终稿" && card?.deletedAt == nil, "\(name)：\(String(describing: card))")
    }
  }

  /// 正文很大（30 万字）的卡：只调过顺序的那一台不把删除顶回去；改过正文的那一台留着。
  @Test(arguments: [false, true])
  func 大正文的卡_清空再删掉_另一台只调顺序删除赢_改过正文留着(edited: Bool) async throws {
    let big = String(repeating: "长文一段，含 emoji 🧪 与换行\n", count: 12_000)
    let task = try await mac.store.createTask(big)
    let other = try await mac.store.createTask("别的")
    try await devices.sync()
    try await phone.store.moveCard(task.id, to: .top(project: task.projectID), after: other.id)
    if edited { try await phone.store.updateCard(task.id) { $0.body += "末尾补一句" } }
    await nextMillisecond()
    try await mac.store.updateCard(task.id) { $0.body = "" }
    try await mac.store.trashCard(task.id)
    try await devices.push(mac)
    try await devices.pull(phone)
    try await devices.sync()
    for (name, rig) in [("mac", mac), ("phone", phone)] {
      let card = try await rig.store.card(task.id)
      if edited {
        #expect(card?.deletedAt == nil && card?.body.hasSuffix("末尾补一句") == true, "\(name)：改过的正文没留住")
      } else {
        #expect(card?.deletedAt != nil, "\(name)：删掉的大卡回来了")
      }
    }
  }
}
