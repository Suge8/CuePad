import CueStore
import Foundation
import Testing

@testable import CueSync

/// "有内容"只有一个定义（`hasContent`：正文、置顶、子卡、Cue 定时），跨设备合并、救回删掉的空任务都读它。
@Suite struct CardContentSyncTests {
  let clock = ManualTiming()
  let devices = try! HostAndPhone()
  var mac: Rig { devices.mac }
  var phone: Rig { devices.phone }

  /// 审查 review-sync 第五轮发现 1：手机先置顶了那件空任务（置顶不算空），宿主随后（还没收到置顶）把它收进回收站：合并只看正文，删的那一版更新，置顶的那件没了，回收站里也不列。
  @Test func 宿主收空任务时手机已置顶它_置顶的那件留着() async throws {
    let empty = try await devices.sessionWithItsTask(timing: clock)
    try await phone.store.updateCard(empty) { $0.isPinned = true }
    await nextMillisecond()
    _ = try await devices.hostBindsNamedTask()
    try await devices.sync()

    for rig in [mac, phone] {
      let card = try await rig.store.card(empty)
      let listed = try await rig.store.trashedCards().contains { $0.id == empty }
      #expect(card?.deletedAt == nil, "置顶的那件被收掉了（回收站里列着：\(listed)）")
    }
  }

  /// 审查 review-sync 第五轮发现 3：手机给那件空任务挂了 Cue 定时（有定时不算空），宿主随后（还没收到定时）把它收进回收站：卡这一行手机没改，删的那一版直接盖过来，
  /// 定时挂在一件删掉的卡上照样到点。
  @Test func 宿主收空任务时手机已给它挂定时_那件留着() async throws {
    let empty = try await devices.sessionWithItsTask(timing: clock)
    _ = try await phone.store.noteCueLine("明早看一眼登录页", source: .you, remindAt: Date().addingTimeInterval(3600), task: empty)
    await nextMillisecond()
    _ = try await devices.hostBindsNamedTask()
    try await devices.sync()

    let card = try await mac.store.card(empty)
    let live = try await mac.store.cueScheduleLines(task: empty).count
    #expect(card?.deletedAt == nil, "挂了定时的那件被收进回收站，定时还有 \(live) 条挂在它上面")
  }

  /// 审查 review-sync 第五轮发现 4：不是冲突也走"内容赢"：用户在 Mac 上先清空一件任务的标题、再删掉它，两步一起推上去（推的是这一行最后的样子）。
  /// 手机本机没有没推的改动，只是还留着旧名字：`keepingContent` 让旧名字赢、改写修改时间推回去，删掉的任务带着清掉的旧名字回来。
  @Test func 清空标题再删掉_另一台没改过它_删掉的任务不复活() async throws {
    let task = try await mac.store.createTask("草稿")
    try await devices.sync()

    try await mac.store.updateCard(task.id) { $0.body = "" }
    try await mac.store.trashCard(task.id)
    try await devices.sync()

    for rig in [mac, phone] {
      let card = try await rig.store.card(task.id)
      #expect(card?.deletedAt != nil, "删掉的任务回来了：\(String(describing: card?.body))")
    }
  }

  /// 只有一张图：合并时正文不空，内容赢。
  @Test func 宿主收空任务时手机给它贴了一张图_那件留着() async throws {
    let empty = try await devices.sessionWithItsTask(timing: clock)
    let picture = "![](cuepad://file/" + String(repeating: "b", count: 64) + ".png)"
    try await phone.store.updateCard(empty) { $0.body = picture }
    await nextMillisecond()
    _ = try await devices.hostBindsNamedTask()
    try await devices.sync()

    for rig in [mac, phone] {
      let card = try await rig.store.card(empty)
      #expect(card?.body == picture && card?.deletedAt == nil, "只有一张图的那件没留住：\(String(describing: card))")
    }
  }

  /// 手机的名字先落到服务器，宿主随后按旧数据收（宿主这边推的时候冲突）：名字留着。
  @Test func 手机的名字先到服务器_宿主推删除时冲突_名字留着() async throws {
    let empty = try await devices.sessionWithItsTask(timing: clock)
    try await phone.store.updateCard(empty) { $0.body = "修登录页" }
    try await devices.push(phone)
    _ = try await devices.hostBindsNamedTask()
    try await devices.push(mac)
    try await devices.sync()

    for rig in [mac, phone] {
      let card = try await rig.store.card(empty)
      #expect(card?.body == "修登录页" && card?.deletedAt == nil, "名字没留住：\(String(describing: card))")
    }
  }

  /// 内容赢、那件回来之后，用户在手机上真的删掉它：删除赢，不被"内容赢"复活。
  @Test func 内容赢之后用户真的删掉它_删除赢() async throws {
    let empty = try await devices.sessionWithItsTask(timing: clock)
    try await phone.store.updateCard(empty) { $0.body = "修登录页" }
    await nextMillisecond()
    _ = try await devices.hostBindsNamedTask()
    try await devices.sync()
    #expect(try await phone.store.card(empty)?.deletedAt == nil)

    try await phone.store.trashCard(empty)
    try await devices.sync()
    for rig in [mac, phone] {
      let card = try await rig.store.card(empty)
      #expect(card?.deletedAt != nil, "用户删掉的又回来了：\(String(describing: card))")
    }
  }

  /// 审查 review-sync 第五轮发现 5：用户在 Mac 上删掉一件没写标题、带一步的任务（那一步被提到上层）；手机还没拉到，改了那一步的字：
  /// 那一步按手机那一版回到删掉的任务下面，`restoreEmptiedParents` 把用户删掉的任务救回来。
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

  /// 审查 review-sync 第七轮发现 1：Mac 上清空一件任务的标题再删掉，手机离线时只拖动过它的顺序（没碰内容），之后先拉。
  /// 原来"本机有没推出去的改动"按整条记录认，手机算"真冲突"，旧名字赢，删掉的任务带着清掉的名字回来。现在只有本机真的改过内容才算。
  @Test func 清空标题再删掉_另一台离线时只调过它的顺序_手机先拉_删掉的任务不复活() async throws {
    let task = try await mac.store.createTask("草稿")
    let other = try await mac.store.createTask("别的")
    try await devices.sync()

    try await phone.store.moveCard(task.id, to: .top(project: task.projectID), after: other.id)
    await nextMillisecond()
    try await mac.store.updateCard(task.id) { $0.body = "" }
    try await mac.store.trashCard(task.id)
    try await devices.push(mac)
    try await devices.pull(phone)
    try await devices.sync()

    for rig in [mac, phone] {
      let card = try await rig.store.card(task.id)
      #expect(card?.deletedAt != nil, "删掉的任务回来了：\(String(describing: card?.body))")
    }
  }

  /// 同上，手机的顺序先推上去，Mac 推删除时冲突：手机那一版只是还留着旧名字，不是改过内容，用户在 Mac 上的删除留着。
  @Test func 清空标题再删掉_另一台离线时只调过它的顺序_顺序先到服务器_删掉的任务不复活() async throws {
    let task = try await mac.store.createTask("草稿")
    let other = try await mac.store.createTask("别的")
    try await devices.sync()

    try await phone.store.moveCard(task.id, to: .top(project: task.projectID), after: other.id)
    try await devices.push(phone)
    await nextMillisecond()
    try await mac.store.updateCard(task.id) { $0.body = "" }
    try await mac.store.trashCard(task.id)
    try await devices.sync()

    for rig in [mac, phone] {
      let card = try await rig.store.card(task.id)
      #expect(card?.deletedAt != nil, "删掉的任务回来了：\(String(describing: card?.body))")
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

  /// 审查 review-sync 第九轮发现 4：上面那两种先后里原卡留在回收站，但两台各多出一张写着旧名字、标着"两个版本"的灵感卡：两边正文不同就建
  /// 冲突副本，不管输的那一边是真改过还是只拿着旧内容。现在只给真改过内容的那一边留副本。
  @Test(arguments: [false, true])
  func 清空标题再删掉_另一台只调过顺序_旧名字不以冲突副本出现(orderFirst: Bool) async throws {
    let task = try await mac.store.createTask("草稿")
    let other = try await mac.store.createTask("别的")
    try await devices.sync()

    try await phone.store.moveCard(task.id, to: .top(project: task.projectID), after: other.id)
    if orderFirst { try await devices.push(phone) }
    await nextMillisecond()
    try await mac.store.updateCard(task.id) { $0.body = "" }
    try await mac.store.trashCard(task.id)
    try await devices.push(mac)
    try await devices.pull(phone)
    try await devices.sync()

    for (name, rig) in [("mac", mac), ("phone", phone)] {
      let original = try await rig.store.card(task.id)
      let copies = try RawDB(rig.fixture.url).rows("SELECT id, quote(conflictOf), quote(todoAt) FROM cards WHERE body = '草稿' AND deletedAt IS NULL")
      #expect(original?.deletedAt != nil, "\(name)：原卡回来了")
      #expect(copies.isEmpty, "\(name)：多出 \(copies.count) 张写着旧名字的卡（id, conflictOf, todoAt）：\(copies)")
    }
  }

  /// S1 的另一支（审查 review-sync 第九轮指出没有用例守着）：Mac 上清空标题再删掉，手机离线时调过它的顺序、又在它下面加了一步，先拉。
  /// 本机在它下面新建、还没推出去的一步也算改过内容：手机上那件当场留着、那一步就在它下面，不先删掉、等那一步推上去再被救回。
  @Test func 清空标题再删掉_另一台离线时调过顺序又在它下面加了一步_手机先拉_当场留着() async throws {
    let task = try await mac.store.createTask("草稿")
    let other = try await mac.store.createTask("别的")
    try await devices.sync()
    try await phone.store.moveCard(task.id, to: .top(project: task.projectID), after: other.id)
    let step = try await phone.store.createTask("先复现", under: task.id)
    await nextMillisecond()
    try await mac.store.updateCard(task.id) { $0.body = "" }
    try await mac.store.trashCard(task.id)
    try await devices.push(mac)
    try await devices.pull(phone)
    #expect(try await phone.store.card(task.id)?.deletedAt == nil, "手机上刚在它下面加了一步，那件被删了")
    try await devices.sync()
    for (name, rig) in [("mac", mac), ("phone", phone)] {
      let (kept, child) = (try await rig.store.card(task.id), try await rig.store.card(step.id))
      #expect(kept?.deletedAt == nil && child?.parentID == task.id, "\(name)：那一步不在它下面")
    }
  }

  /// 卡在升到第 111 步之前就同步过：去掉第 111 步加的两列、退回第 110 版，重开库，升级照真的那样跑一遍。
  private func upgradedFrom110(_ rigs: [Rig]) throws {
    for rig in rigs {
      try RawDB(rig.fixture.url).exec(
        """
        ALTER TABLE syncRecords DROP COLUMN syncedBody; ALTER TABLE syncRecords DROP COLUMN syncedPinned;
        PRAGMA user_version = \(CueStore.supportedSchemaVersions.upperBound - 1);
        """)
      _ = try Fixture(directory: rig.fixture.directory, host: nil)
    }
  }

  /// 审查 review-sync 第九轮发现 1：上面两条在升级前就同步过的卡上（两台都已升级，卡是升级前同步的）。原来第 111 步加的那一列对已有记录全是空的，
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

  /// 审查 review-sync 第九轮发现 3：S2 的另一种先后。手机改那一步后先推、还没拉到删除（回到网上时推与拉各走各的），这时一台新装的设备
  /// 第一次同步：它拉到"删掉的空父任务 + 指着它的一步"，先救回、后提上层，删掉的父任务在三台上被救回。
  /// 接受（第十轮）：窗口是从手机推上去到任何一台已知删除的设备拉到那一步为止，通常几秒。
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

    var cards: [(String, Card?)] = []
    for (name, rig) in [("mac", mac), ("phone", phone), ("ipad", ipad)] { cards.append((name, try await rig.store.card(parent.id))) }
    withKnownIssue("接受：新设备第一次同步正好落在手机推了那一步、还没拉到删除的几秒里，删掉的父任务被救回") {
      for (name, card) in cards { #expect(card?.deletedAt != nil, "\(name)：用户删掉的任务被救回来了") }
    }
  }
}
