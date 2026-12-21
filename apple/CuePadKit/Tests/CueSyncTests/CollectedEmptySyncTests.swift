import CueStore
import Foundation
import Testing

@testable import CueSync

/// 回收站与宿主自动收的空卡：回收站不列它们，"清空"不清它们，它们进回收站七天后由宿主清掉。
@Suite struct CollectedEmptySyncTests {
  let clock = ManualTiming()
  let devices = try! HostAndPhone()
  var mac: Rig { devices.mac }
  var phone: Rig { devices.phone }

  /// 审查 review-sync 第五轮发现 2：宿主收进回收站之后，用户在 Mac 上清空回收站（回收站列表里看不到这件，但照样清除）；手机还没拉到，给它起了名。
  /// 手机先拉：墓碑无条件删掉本机没推出去的改动，名字没了。
  @Test func 清空回收站时手机正给收掉的空任务起名_先拉_名字留着() async throws {
    let empty = try await devices.sessionWithItsTask(timing: clock)
    _ = try await devices.hostBindsNamedTask()
    #expect(try await mac.store.trashedCards().allSatisfy { $0.id != empty }, "回收站不列它")
    try await mac.store.emptyTrash()
    try await devices.push(mac)

    try await phone.store.updateCard(empty) { $0.body = "修登录页" }
    try await devices.pull(phone)
    try await devices.push(phone)
    try await devices.sync()

    for rig in [mac, phone] {
      let card = try await rig.store.card(empty)
      #expect(card?.body == "修登录页", "刚起的名字被清除盖掉了：\(String(describing: card))")
    }
  }

  /// 同上，手机先推：服务器回 unknownItem，手机丢掉元数据当新记录重建，那件带着会话的绑定回来，会话又挂两件。
  @Test func 清空回收站时手机正给收掉的空任务起名_先推_会话只挂一件() async throws {
    let empty = try await devices.sessionWithItsTask(timing: clock)
    _ = try await devices.hostBindsNamedTask()
    try await mac.store.emptyTrash()
    try await devices.push(mac)

    try await phone.store.updateCard(empty) { $0.body = "修登录页" }
    try await devices.push(phone)
    try await devices.push(phone)
    try await devices.sync()

    let kept = try await mac.store.card(empty)
    let open = try await devices.openTasks(of: "s1", on: mac)
    let bodies = open.map(\.body)
    #expect(open.count == 1, "名字 \(String(describing: kept?.body))，会话挂着 \(bodies)")
  }

  /// 回收站里看不见的空任务（宿主自动收的）自己到期清：宿主在每天的清理里清掉进回收站超过 7 天的，不到期的留着；手机上不清。
  @Test func 宿主自动收的空任务_进回收站七天后由宿主清掉() async throws {
    let clock = ManualTiming()
    let devices = try HostAndPhone(timing: clock.timing)
    let (mac, phone) = (devices.mac, devices.phone)
    let empty = try await devices.sessionWithItsTask(timing: clock)
    _ = try await devices.hostBindsNamedTask()
    #expect(try await mac.store.card(empty)?.deletedAt != nil)
    try await devices.sync()
    try await phone.store.purgeCollectedEmptyTasks()
    try await mac.store.purgeCollectedEmptyTasks()
    #expect(try await mac.store.card(empty) != nil, "不到七天：留着")
    clock.advance(.seconds(CueStore.collectedEmptyLifetime + 1))
    try await phone.store.purgeCollectedEmptyTasks()
    #expect(try await phone.store.card(empty) != nil, "手机上不清")
    try await mac.store.purgeCollectedEmptyTasks()
    #expect(try await mac.store.card(empty) == nil)
    try await devices.sync()
    #expect(try await phone.store.card(empty) == nil, "清除随同步到手机")
    #expect(try await devices.openTasks(of: "s1", on: mac).count == 1, "会话照旧挂着有名的那件")
  }

  /// 审查 review-sync 第七轮 S5：会话自己的那件任务没写字（界面上用会话的标题当名字），他删掉它：原来回收站不列、七天后被宿主清掉，
  /// 只能靠删掉那一刻的撤销救回。现在只藏被别的任务盖住的那件；会话自己的那件照列、不到期清，清空回收站时一起清。
  @Test func 删掉会话自己那件没写字的任务_回收站列着_七天后宿主不清() async throws {
    let clock = ManualTiming()
    let devices = try HostAndPhone(timing: clock.timing)
    let (mac, phone) = (devices.mac, devices.phone)
    let own = try await devices.sessionWithItsTask(timing: clock)
    try await phone.store.trashCard(own)
    try await devices.sync()
    for rig in [mac, phone] { #expect(try await rig.store.trashedCards().map(\.id) == [own]) }
    clock.advance(.seconds(CueStore.collectedEmptyLifetime + 1))
    try await mac.store.purgeCollectedEmptyTasks()
    #expect(try await mac.store.card(own) != nil, "不到期清")
    try await phone.store.emptyTrash()
    try await devices.sync()
    #expect(try await mac.store.card(own) == nil, "清空回收站时一起清")
  }

  /// 审查 review-sync 第七轮发现 3：宿主收进回收站的空任务，手机离线时给它起了名；七天后宿主清掉它。手机回来先拉：原来墓碑无条件删掉本机
  /// 没推出去的改动，名字没了。现在同步来的删除遇到本机改过的内容不删，当新记录重推，与先推的那一种结果一样。
  @Test func 到期清掉之后_离线时给它起过名的手机先拉_名字留着() async throws {
    let clock = ManualTiming()
    let devices = try HostAndPhone(timing: clock.timing)
    let (mac, phone) = (devices.mac, devices.phone)
    let empty = try await devices.sessionWithItsTask(timing: clock)
    _ = try await devices.hostBindsNamedTask()
    try await devices.push(mac)

    try await phone.store.updateCard(empty) { $0.body = "修登录页" }
    clock.advance(.seconds(CueStore.collectedEmptyLifetime + 1))
    try await mac.store.purgeCollectedEmptyTasks()
    #expect(try await mac.store.card(empty) == nil, "宿主到期清掉了")
    try await devices.push(mac)

    try await devices.pull(phone)
    try await devices.push(phone)
    try await devices.sync()

    for rig in [mac, phone] {
      let card = try await rig.store.card(empty)
      #expect(card?.body == "修登录页", "离线时起的名字被到期清除盖掉了：\(String(describing: card))")
    }
  }

  /// 同上，手机先推：当新记录存回。存回的是挂着会话的那件，宿主随即收：会话只挂一件，起的名字留在某一件上。
  @Test func 到期清掉之后_离线时给它起过名的手机先推_名字留着_会话只挂一件() async throws {
    let clock = ManualTiming()
    let devices = try HostAndPhone(timing: clock.timing)
    let (mac, phone) = (devices.mac, devices.phone)
    let empty = try await devices.sessionWithItsTask(timing: clock)
    _ = try await devices.hostBindsNamedTask()
    try await devices.push(mac)

    try await phone.store.updateCard(empty) { $0.body = "修登录页" }
    clock.advance(.seconds(CueStore.collectedEmptyLifetime + 1))
    try await mac.store.purgeCollectedEmptyTasks()
    try await devices.push(mac)
    try await devices.push(phone)
    try await devices.push(phone)
    try await devices.sync()

    let back = try await mac.store.card(empty)
    let open = try await devices.openTasks(of: "s1", on: mac)
    #expect(back?.body == "修登录页" && back?.deletedAt == nil, "名字：\(String(describing: back))")
    #expect(open.count == 1, "会话挂着 \(open.map(\.body))；存回的那件挂着 \(String(describing: back?.piSessionID))")
  }

  /// 审查 review-sync 第九轮发现 5：盖住它的有名那件随后做完归档、或删掉，宿主早先收掉的空任务原来会冒进回收站（名字与那件一样）、不再到期清：
  /// 回收站看的是"会话现在归不归另一件"，宿主收它时看的是另一个判断，两处会分叉。现在收的那一刻记下（`Mark.collected`），回收站只认它。
  @Test(arguments: ["archive", "trash"])
  func 宿主收的空任务_盖住它的那件随后归档或删掉_回收站里仍不列_到期照清(leave: String) async throws {
    let clock = ManualTiming()
    let devices = try HostAndPhone(timing: clock.timing)
    let (mac, phone) = (devices.mac, devices.phone)
    let empty = try await devices.sessionWithItsTask(timing: clock)
    let named = try await devices.hostBindsNamedTask()
    try await devices.sync()
    #expect(try await mac.store.card(empty)?.deletedAt != nil, "前提：宿主收了空的那件")
    #expect(try await mac.store.trashedCards().map(\.id).contains(empty) == false, "前提：回收站不列")

    if leave == "archive" {
      _ = try await phone.store.completeTask(named, stoppingBusy: false)
      _ = try await phone.store.archive(named)
    } else {
      try await phone.store.trashCard(named)
    }
    try await devices.sync()

    for (name, rig) in [("mac", mac), ("phone", phone)] {
      let listed = try await rig.store.trashedCards().map { $0.body.isEmpty ? "（空）" + $0.id.uuidString.prefix(4) : $0.body }
      #expect(try await rig.store.trashedCards().map(\.id).contains(empty) == false, "\(name)：收掉的空任务冒出来了，回收站列着 \(listed)")
    }
    clock.advance(.seconds(CueStore.collectedEmptyLifetime + 1))
    try await mac.store.purgeCollectedEmptyTasks()
    #expect(try await mac.store.card(empty) == nil, "到期没清")
  }
}
