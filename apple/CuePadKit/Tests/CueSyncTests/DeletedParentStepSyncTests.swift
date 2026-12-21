import CueStore
import Foundation
import Testing

@testable import CueSync

/// 删掉的任务下面的一步：一件任务改过内容没有只看它自己的正文、置顶，下面的一步是单独的记录，父任务删了一律提到上层（同步来的、
/// 本机新建还没推出去的都一样），推出去，服务器上不留指着删掉的父任务的一步。那一步不丢，删除也算数，谁先上线结果一样。
@Suite struct DeletedParentStepSyncTests {
  let devices = try! HostAndPhone()
  var mac: Rig { devices.mac }
  var phone: Rig { devices.phone }

  /// 审查 review-sync 第五轮发现 5：用户在 Mac 上删掉一件没写标题、带一步的任务（那一步被提到上层）；手机还没拉到，改了那一步的字：
  /// 那一步按手机那一版回到删掉的任务下面，原来把用户删掉的任务救回来。
  @Test func 用户删掉没标题带一步的任务_另一台改了那一步_删掉的任务不复活() async throws {
    let parent = try await mac.store.createTask("草稿")
    let step = try await mac.store.createTask("先复现", under: parent.id)
    try await mac.store.updateCard(parent.id) { $0.body = "" }
    try await devices.sync()

    try await mac.store.trashCard(parent.id)
    try await devices.push(mac)
    await nextMillisecond()
    try await phone.store.updateCard(step.id) { $0.body = "先复现（手机上改）" }
    try await devices.sync()

    for rig in [mac, phone] {
      let card = try await rig.store.card(parent.id)
      #expect(card?.deletedAt != nil, "用户删掉的任务被救回来了")
    }
  }

  /// 审查 review-sync 第七轮发现 2：第五轮发现 5 的先后之后，服务器上那一步仍指着删掉的父任务（手机那一版赢）。一台从没见过这两条的设备
  /// （新装、或离线很久）第一次拉：两条对它都是"新来的"，删掉的父任务被救回来，推上去，别的设备也跟着回来。
  /// 现在收到那一步的设备把它再提到上层、推出去，服务器上不再有指着删掉的父任务的一步。
  @Test func 删掉没标题带一步的任务_另一台改了那一步_新装的设备第一次同步时也不复活() async throws {
    let parent = try await mac.store.createTask("草稿")
    let step = try await mac.store.createTask("先复现", under: parent.id)
    try await mac.store.updateCard(parent.id) { $0.body = "" }
    try await devices.sync()

    try await mac.store.trashCard(parent.id)
    try await devices.push(mac)
    await nextMillisecond()
    try await phone.store.updateCard(step.id) { $0.body = "先复现（手机上改）" }
    try await devices.sync()
    #expect(try await mac.store.card(parent.id)?.deletedAt != nil, "前提：两台都没救回")

    let ipad = try Rig(timing: .system, host: nil)
    try await devices.pull(ipad)
    try await devices.push(ipad)
    try await devices.sync()
    try await devices.pull(ipad)

    for (name, rig) in [("mac", mac), ("phone", phone), ("ipad", ipad)] {
      let card = try await rig.store.card(parent.id)
      #expect(card?.deletedAt != nil, "\(name)：用户删掉的任务被救回来了")
    }
  }

  /// 同一先后：那一步没被救回的父任务带走，两台上都看得见（不因为父任务删了而藏起来）。
  @Test func 删掉没标题带一步的任务_另一台改了那一步_那一步两台都看得见() async throws {
    let parent = try await mac.store.createTask("草稿")
    let step = try await mac.store.createTask("先复现", under: parent.id)
    try await mac.store.updateCard(parent.id) { $0.body = "" }
    try await devices.sync()

    try await mac.store.trashCard(parent.id)
    try await devices.push(mac)
    await nextMillisecond()
    try await phone.store.updateCard(step.id) { $0.body = "先复现（手机上改）" }
    try await devices.sync()

    for rig in [mac, phone] {
      let shown = try await rig.store.tasks(.todo, .inProgress).flatMap(\.tasks).map(\.id)
      let card = try await rig.store.card(step.id)
      #expect(shown.contains(step.id), "那一步看不见了：\(String(describing: card))")
    }
  }

  /// Mac 上清空标题再删掉；手机离线时在它下面加了一步（`reordered`：还调过它的顺序）。原来两条规矩管这件事、说的相反：手机上"在它下面新建了
  /// 一步"算这件改过内容，任务赢过删除；同步来的一步挂在删掉的父任务下，那一步提到上层、父任务不救。哪条先触发看谁先上线（审查 review-sync
  /// 第九轮、第十轮发现 2）：手机先拉时那件当场留着；手机推完又拉过一次 Mac 才回来时，那件以空白任务回来、那一步单独成一件。
  /// 现在并成一条：任务改过内容没有只看它自己的正文、置顶；父任务删了，下面的一步一律提到上层。几种先后结果一样：任务在回收站，
  /// 那一步在上层（手机一拉到删除就提上去，不等 Mac 回来）、两台都看得见，没有空白任务、没有冲突副本。
  @Test(arguments: ["手机先拉", "手机先拉_推完又拉过一次_Mac才回", "手机先推_Mac后回", "手机先推_又拉过一次_Mac才回", "Mac删时离线_手机先推"], [false, true])
  func 清空标题再删掉_另一台离线时在它下面加了一步_任务在回收站_那一步在上层(order: String, reordered: Bool) async throws {
    let task = try await mac.store.createTask("草稿")
    let other = try await mac.store.createTask("别的")
    try await devices.sync()
    if reordered { try await phone.store.moveCard(task.id, to: .top(project: task.projectID), after: other.id) }
    let step = try await phone.store.createTask("先复现", under: task.id)
    await nextMillisecond()
    try await mac.store.updateCard(task.id) { $0.body = "" }
    try await mac.store.trashCard(task.id)
    if order != "Mac删时离线_手机先推" { try await devices.push(mac) }
    switch order {
    case "手机先拉":
      try await devices.pull(phone)
      try await devices.push(phone)
    case "手机先拉_推完又拉过一次_Mac才回":
      try await devices.pull(phone)
      try await devices.push(phone)
      try await devices.pull(phone)
    case "手机先推_又拉过一次_Mac才回":
      try await devices.push(phone)
      try await devices.pull(phone)
    default:
      try await devices.push(phone)
    }
    if order.contains("拉") {
      #expect(try await phone.store.card(step.id)?.parentID == nil, "手机拉到删除时那一步还挂在删掉的任务下面，要等 Mac 回来才提上去")
    }
    try await devices.pull(mac)
    try await devices.push(mac)
    try await devices.pull(phone)
    try await devices.sync()
    for (name, rig) in [("mac", mac), ("phone", phone)] {
      let (gone, lifted) = (try await rig.store.card(task.id), try await rig.store.card(step.id))
      let open = try await rig.store.tasks(.todo, .inProgress).flatMap(\.tasks)
      let copies = try RawDB(rig.fixture.url).rows("SELECT body FROM cards WHERE conflictOf = '\(task.id.uuidString.lowercased())'")
      #expect(gone?.deletedAt != nil, "\(name)：删掉的那件回来了，正文 \(String(describing: gone?.body))")
      #expect(try await rig.store.trashedCards().contains { $0.id == task.id }, "\(name)：回收站没列他删的那件")
      #expect(lifted?.deletedAt == nil && lifted?.parentID == nil, "\(name)：那一步没在上层：\(String(describing: lifted?.parentID))")
      #expect(Set(open.map(\.id)) == [other.id, step.id], "\(name)：看板上是 \(open.map(\.body))")
      #expect(copies.isEmpty, "\(name)：多出冲突副本 \(copies)")
    }
  }

  /// 审查 review-sync 第九轮发现 3：S2 的另一种先后。手机改那一步后先推、还没拉到删除（回到网上时推与拉各走各的），这时一台新装的设备
  /// 第一次同步：它拉到"删掉的空父任务 + 指着它的一步"，原来先救回、后提上层，删掉的父任务在三台上被救回（第十轮接受过）。
  /// 现在新来的一步不救父任务，只提上层。
  @Test func 删掉没标题带一步的任务_手机改了那一步先推后拉_新装的设备这时第一次同步_不复活() async throws {
    let parent = try await mac.store.createTask("草稿")
    let step = try await mac.store.createTask("先复现", under: parent.id)
    try await mac.store.updateCard(parent.id) { $0.body = "" }
    try await devices.sync()

    try await mac.store.trashCard(parent.id)
    try await devices.push(mac)
    await nextMillisecond()
    try await phone.store.updateCard(step.id) { $0.body = "先复现（手机上改）" }
    try await devices.push(phone)
    try await devices.push(phone)

    let ipad = try Rig(timing: .system, host: nil)
    try await devices.pull(ipad)
    try await devices.push(ipad)
    try await devices.sync()
    try await devices.pull(ipad)

    for (name, rig) in [("mac", mac), ("phone", phone), ("ipad", ipad)] {
      #expect(try await rig.store.card(parent.id)?.deletedAt != nil, "\(name)：用户删掉的任务被救回来了")
      #expect(try await rig.store.card(step.id)?.parentID == nil, "\(name)：那一步没在上层")
    }
  }

  /// 审查 review-sync 第十轮补的反向用例：删的那台删时把那一步提到上层；另一台的库里那一步还挂在它下面，只调过它的顺序：删除赢
  /// （不因为本机挂着旧的一步就算"有内容的改过"），那一步两台都在上层。
  @Test func 删掉没标题带一步的任务_另一台只调过它的顺序_手机先拉_删掉的不复活_那一步两台都在() async throws {
    let parent = try await mac.store.createTask("草稿")
    let other = try await mac.store.createTask("别的")
    let step = try await mac.store.createTask("先复现", under: parent.id)
    try await devices.sync()
    try await phone.store.moveCard(parent.id, to: .top(project: parent.projectID), after: other.id)
    await nextMillisecond()
    try await mac.store.updateCard(parent.id) { $0.body = "" }
    try await mac.store.trashCard(parent.id)
    try await devices.push(mac)
    try await devices.pull(phone)
    try await devices.sync()
    for (name, rig) in [("mac", mac), ("phone", phone)] {
      let card = try await rig.store.card(parent.id)
      #expect(card?.deletedAt != nil, "\(name)：删掉的任务回来了")
      #expect(try await rig.store.card(step.id)?.parentID == nil, "\(name)：那一步没在上层")
    }
  }

  /// 审查 review-sync 第十一轮发现 2（改前就有）：父任务不是进回收站、而是被永久删掉（清空回收站）时，手机离线时在它下面加的那一步。
  /// 原来"提到上层"只认还在库里的已删父任务，清除之后那一步一直指着没有的父任务，服务器上也留着。现在同步来的删除先把下面的卡提上去再删。
  @Test(arguments: [true, false])
  func 父任务被清空回收站时手机离线加的一步_两台看板上都在_在上层(phonePullsFirst: Bool) async throws {
    let task = try await mac.store.createTask("草稿")
    try await devices.sync()
    let step = try await phone.store.createTask("先复现", under: task.id)
    await nextMillisecond()
    try await mac.store.trashCard(task.id)
    try await mac.store.emptyTrash()
    try await devices.push(mac)
    if phonePullsFirst { try await devices.pull(phone) }
    try await devices.sync()
    try await devices.sync()
    for (name, rig) in [("mac", mac), ("phone", phone)] {
      let s = try await rig.store.card(step.id)
      let shown = try await rig.store.tasks(.todo, .inProgress).flatMap(\.tasks).contains { $0.id == step.id }
      let parentGone = try await rig.store.card(task.id) == nil
      #expect(s != nil && s?.deletedAt == nil && shown, "\(name)：那一步 \(s == nil ? "没了" : "在库里")、看板上 \(shown)、挂在 \(String(describing: s?.parentID))；那件 \(parentGone ? "已清除" : "还在")")
      #expect(s?.parentID == nil, "\(name)：那一步还指着清除了的任务")
    }
  }

  /// 审查 review-sync 第十一轮：提上去的那一步落在哪：删掉的任务原来的项目、原来的位置（它前后的两件之间），两台一样。
  @Test func 提上去的那一步落在删掉的任务原来的项目与位置_两台一样() async throws {
    let project = try await mac.store.createProject(name: "圆桌", color: "#111")
    _ = try await mac.store.createTask("后一件", in: project.id)
    let task = try await mac.store.createTask("草稿", in: project.id)
    _ = try await mac.store.createTask("前一件", in: project.id)
    try await devices.sync()
    let step = try await phone.store.createTask("先复现", under: task.id)
    await nextMillisecond()
    try await mac.store.updateCard(task.id) { $0.body = "" }
    try await mac.store.trashCard(task.id)
    try await devices.push(mac)
    try await devices.pull(phone)
    try await devices.sync()
    try await devices.sync()
    var orders: [[String]] = []
    for (name, rig) in [("mac", mac), ("phone", phone)] {
      let s = try await rig.store.card(step.id)
      #expect(s?.projectID == project.id, "\(name)：那一步不在原来的项目里")
      let rows = try RawDB(rig.fixture.url).rows(
        "SELECT body FROM cards WHERE projectID = '\(project.id.uuidString.lowercased())' AND parentID IS NULL AND deletedAt IS NULL ORDER BY sortKey, id")
      orders.append(rows.map { $0[0] })
      #expect(rows.map { $0[0] } == ["前一件", "先复现", "后一件"], "\(name)：顺序 \(rows.map { $0[0] })")
    }
    #expect(orders[0] == orders[1])
  }

  /// 审查 review-sync 第十一轮：三台：Mac 删掉没标题、带一步的任务（删时把那一步提上去）；手机随后改了那一步的字（它那一版还指着父任务，后写的赢）；
  /// 这一版到了 Mac 与 iPad，手机自己又拉到删除，三台各提一次。几轮之后三台一样、不再来回写、没有"两个版本"。
  @Test func 三台各把同一步提到上层_几轮之后一样且不再来回写() async throws {
    let ipad = try Rig(timing: .system, host: nil)
    let task = try await mac.store.createTask("草稿")
    let step = try await mac.store.createTask("先复现", under: task.id)
    try await mac.store.updateCard(task.id) { $0.body = "" }
    try await devices.sync()
    try await devices.pull(ipad)

    try await mac.store.trashCard(task.id)
    await nextMillisecond()
    try await phone.store.updateCard(step.id) { $0.body = "先复现（手机上改）" }
    try await devices.push(mac)
    try await devices.push(phone)
    try await devices.pull(ipad)
    try await devices.pull(mac)
    try await devices.pull(phone)
    for _ in 0..<3 {
      try await devices.push(ipad)
      try await devices.sync()
      try await devices.pull(ipad)
    }
    var keys: [String] = []
    for (name, rig) in [("mac", mac), ("phone", phone), ("ipad", ipad)] {
      let s = try await rig.store.card(step.id)
      keys.append(s?.sortKey ?? "?")
      #expect(s?.parentID == nil && s?.body == "先复现（手机上改）", "\(name)：\(String(describing: s?.parentID)) \(String(describing: s?.body))")
      #expect(try await rig.store.card(task.id)?.deletedAt != nil, "\(name)：删掉的任务回来了")
      let copies = try RawDB(rig.fixture.url).rows("SELECT body FROM cards WHERE conflictOf IS NOT NULL AND deletedAt IS NULL")
      #expect(copies.isEmpty, "\(name)：多出两个版本 \(copies)")
      let left = try await pending(rig)
      #expect(left == 0, "\(name)：几轮之后还有 \(left) 条要推")
    }
    #expect(Set(keys).count == 1, "三台的位置不一样：\(keys)")
  }

  /// 审查 review-sync 第十一轮，接受、按现状钉住：用户随后把删掉的任务从回收站恢复，提上去的那一步不回到它下面，恢复出来的是一件空白任务。
  /// 与本机"删掉再从回收站恢复"一样：只有撤销会把那一步收回去。
  @Test func 接受_删掉的任务被恢复_提上去的那一步不回去_恢复的是一件空白任务() async throws {
    let task = try await mac.store.createTask("草稿")
    try await devices.sync()
    let step = try await phone.store.createTask("先复现", under: task.id)
    await nextMillisecond()
    try await mac.store.updateCard(task.id) { $0.body = "" }
    try await mac.store.trashCard(task.id)
    try await devices.sync()
    try await mac.store.restoreCard(task.id)
    try await devices.sync()
    for (name, rig) in [("mac", mac), ("phone", phone)] {
      let (t, s) = (try await rig.store.card(task.id), try await rig.store.card(step.id))
      #expect(t?.deletedAt == nil, "\(name)：恢复后还在回收站")
      #expect(s?.parentID == nil, "\(name)：那一步回到了它下面")
    }
  }

  private func pending(_ rig: Rig) async throws -> Int {
    var count = 0
    for lane in Lane.allCases {
      let batch = try await rig.coordinator.nextBatch(lane, limit: .max)
      count += batch.saves.count + batch.deletes.count
    }
    return count
  }
}
