import CueStore
import Foundation
import Testing

@testable import CueSync

/// 跨设备合并时一件任务"有内容、改过内容"只看它自己的正文、置顶（本机挂了还没推上去的 Cue 定时也算）；下面的一步是单独的记录，
/// 父任务删了就提到上层。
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

  /// 审查 review-sync 第十轮发现 3：手机在它下面加了一步、碰过它本身（置顶又取消），Mac 随后改了它的名字、后写的赢。原来"下面新建了一步"
  /// 也算手机改过内容，两台各多出一张写着旧名字的"两个版本"。那一步是单独的记录、不会丢，手机这一边的正文、置顶没改过，不留副本。
  @Test func 手机只在它下面加了一步_Mac随后改了它的名字_不多出两个版本() async throws {
    let task = try await mac.store.createTask("草稿")
    try await devices.sync()
    let step = try await phone.store.createTask("先复现", under: task.id)
    try await phone.store.updateCard(task.id) { $0.isPinned = false }
    await nextMillisecond()
    try await mac.store.updateCard(task.id) { $0.body = "终稿" }
    try await devices.push(mac)
    try await devices.pull(phone)
    try await devices.sync()
    for (name, rig) in [("mac", mac), ("phone", phone)] {
      let copies = try RawDB(rig.fixture.url).rows("SELECT body FROM cards WHERE conflictOf = '\(task.id.uuidString.lowercased())' AND deletedAt IS NULL")
      #expect(copies.isEmpty, "\(name)：多出写着旧名字的冲突副本 \(copies)")
      #expect(try await rig.store.card(step.id)?.parentID == task.id, "\(name)：那一步不在它下面")
    }
  }

  /// 审查 review-sync 第十一轮补的守卫（原来没有用例守"本机没推的定时算改过内容"，`scheduledHere`）：挂定时的那台对这件还有没推出去的改动
  /// （调过顺序），本机挂了没推的定时算改过内容，那件当场留着、推回去。手机先拉。
  @Test func 清空标题再删掉_手机离线时调过顺序又挂了定时_手机先拉_那件当场留着() async throws {
    let task = try await mac.store.createTask("草稿")
    let other = try await mac.store.createTask("别的")
    try await devices.sync()
    try await phone.store.moveCard(task.id, to: .top(project: task.projectID), after: other.id)
    _ = try await phone.store.noteCueLine("明早看一眼登录页", source: .you, remindAt: Date().addingTimeInterval(3600), task: task.id)
    await nextMillisecond()
    try await mac.store.updateCard(task.id) { $0.body = "" }
    try await mac.store.trashCard(task.id)
    try await devices.push(mac)
    try await devices.pull(phone)
    #expect(try await phone.store.card(task.id)?.deletedAt == nil, "手机拉到删除时那件当场进了回收站，要等 Mac 收到定时才回来")
    try await devices.sync()
    try await devices.sync()
    for (name, rig) in [("mac", mac), ("phone", phone)] {
      #expect(try await rig.store.card(task.id)?.deletedAt == nil, "\(name)：挂了定时的那件没留住")
    }
  }

  /// 审查 review-sync 第十一轮补的守卫：删掉的那一版空不空只看它自己的正文、置顶，不把本机挂在它下面的一步算进去（第十轮 f0a906956）。
  /// 原来守它的"手机先拉_当场留着"这一轮按新规则删了。手机离线时改了名又在它下面加了一步，Mac 清空标题再删掉，手机先拉：名字留着、那一步仍在它下面。
  @Test func 清空标题再删掉_手机离线时改了名又在它下面加了一步_手机先拉_名字留着() async throws {
    let task = try await mac.store.createTask("草稿")
    try await devices.sync()
    try await phone.store.updateCard(task.id) { $0.body = "修登录页" }
    let step = try await phone.store.createTask("先复现", under: task.id)
    await nextMillisecond()
    try await mac.store.updateCard(task.id) { $0.body = "" }
    try await mac.store.trashCard(task.id)
    try await devices.push(mac)
    try await devices.pull(phone)
    try await devices.push(phone)
    try await devices.sync()
    try await devices.sync()
    for (name, rig) in [("mac", mac), ("phone", phone)] {
      let (t, s) = (try await rig.store.card(task.id), try await rig.store.card(step.id))
      #expect(t?.deletedAt == nil && t?.body == "修登录页", "\(name)：手机起的名字没留住：\(String(describing: t?.body)) 删于 \(String(describing: t?.deletedAt))")
      #expect(s?.parentID == task.id, "\(name)：那一步不在它下面：\(String(describing: s?.parentID))")
    }
  }

  /// 审查 review-sync 第十一轮发现 1：同步来的永久删除遇到本机没推的定时，那件留着、当新记录重推。Mac 清空标题、删掉、清空回收站；
  /// 手机离线时给它挂了 Cue 定时。原来手机留着那件，却没写过它，不在增量推送里，一直没推出去：Mac 上没有它，定时挂在没有的任务上。
  @Test func 清空回收站时手机离线给它挂了定时_那件留着_定时挂在活着的任务上() async throws {
    let task = try await mac.store.createTask("草稿")
    try await devices.sync()
    _ = try await phone.store.noteCueLine("明早看一眼登录页", source: .you, remindAt: Date().addingTimeInterval(3600), task: task.id)
    await nextMillisecond()
    try await mac.store.updateCard(task.id) { $0.body = "" }
    try await mac.store.trashCard(task.id)
    try await mac.store.emptyTrash()
    try await devices.push(mac)
    try await devices.pull(phone)
    let kept = try await phone.store.card(task.id) != nil
    let queued = try await pending(phone)
    try await devices.sync()
    try await devices.sync()
    let left = try await pending(phone)
    #expect(left == 0, "手机拉到清除后留着那件：\(kept)，那时待推 \(queued) 条；两轮同步之后还有 \(left) 条")
    let macHas = try await mac.store.card(task.id) != nil
    let phoneRecord = try RawDB(phone.fixture.url).rows("SELECT pushedModifiedAt FROM syncRecords WHERE recordName = '\(task.id.uuidString.lowercased())'")
    #expect(!kept || macHas, "手机留着那件，却一直没推出去（手机上它的同步记录 \(phoneRecord)），Mac 上没有它、定时挂在没有的任务上")
    for (name, rig) in [("mac", mac), ("phone", phone)] {
      let card = try await rig.store.card(task.id)
      let lines = try await rig.store.cueScheduleLines(task: task.id).count
      #expect(card != nil && card?.deletedAt == nil, "\(name)：挂了定时的那件没了（定时还有 \(lines) 条挂着它）")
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
