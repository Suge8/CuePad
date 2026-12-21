import CueStore
import Foundation
import Testing

@testable import CueSync

/// 规则 3 由宿主收到底：一条会话同一时刻只挂一件没做完的顶层任务（`tidyTasks`），有名的多出来解绑、空的多出来收走，结束了的会话也收。
@Suite struct SessionTidySyncTests {
  let clock = ManualTiming()
  let devices = try! HostAndPhone()
  var mac: Rig { devices.mac }
  var phone: Rig { devices.phone }

  /// 审查 review-sync 第五轮发现 6：宿主收空任务时手机正给它起名：名字留着（已有用例），但那件回来时还挂在会话上，会话同时挂着两件有名的没做完任务。
  @Test func 内容赢之后_会话只挂一件() async throws {
    let empty = try await devices.sessionWithItsTask(timing: clock)
    try await phone.store.updateCard(empty) { $0.body = "修登录页" }
    await nextMillisecond()
    _ = try await devices.hostBindsNamedTask()
    try await devices.sync()

    for rig in [mac, phone] {
      let open = try await devices.openTasks(of: "s1", on: rig)
      let bodies = open.map(\.body)
      #expect(open.count == 1, "会话该只挂一件，实际 \(bodies)")
    }
  }

  /// 审查 review-sync 第五轮发现 7：旧数据的手机（还没拉到 Mac 给空任务起的名）把另一件有名任务并给这条会话：手机按它手上的数据判"占着的是空的"，照挂；
  /// 宿主收到后不再判，两件有名任务挂在同一条会话上。
  @Test func 旧数据的手机并入有名任务_宿主上会话只挂一件() async throws {
    let empty = try await devices.sessionWithItsTask(timing: clock)
    try await mac.store.updateCard(empty) { $0.body = "重构登录" }
    try await devices.push(mac)

    let other = try await phone.store.createTask("修登录页")
    try await phone.store.bindSession("s1", to: other.id)
    try await devices.sync()

    for rig in [mac, phone] {
      let open = try await devices.openTasks(of: "s1", on: rig)
      let bodies = open.map(\.body)
      #expect(open.count == 1, "会话该只挂一件，实际 \(bodies)")
    }
  }

  /// 审查 review-sync 第五轮发现 7：发现 1 的先后（旧数据的手机带一件有名卡对会话说话），这回看会话挂几件：宿主送达时照挂（`linkDeliveredCardInTransaction` 不查占没占）。
  @Test func 旧数据的手机带有名卡对会话说话_送达后会话只挂一件() async throws {
    let executor = DeliveryExecutor(store: mac.store, hostID: "mac", timing: clock.timing, onIssue: { Issue.record("\($0)") }) { _, _ in .succeeded }
    let empty = try await devices.sessionWithItsTask(timing: clock)
    try await mac.store.updateCard(empty) { $0.body = "重构登录" }
    try await devices.push(mac)
    let other = try await phone.store.createTask("修登录页")
    let said = try await phone.store.requestDelivery("交给你", to: SendTarget(kind: .piSession, name: "会话", ref: "s1"), on: "mac", card: other.id)
    try await devices.sync()
    try await executor.start()
    let saidID = said.id
    let status = try await eventually(mac.store, { try $0.deliveryRequest(saidID)?.status }) { $0 == .known(.succeeded) || $0 == .known(.failed) }
    try await devices.sync()
    let open = try await devices.openTasks(of: "s1", on: mac)
    let bodies = open.map(\.body)
    #expect(open.count == 1, "那句话 \(String(describing: status))，会话挂着 \(bodies)")
    await executor.stop()
  }

  /// 审查 review-sync 第五轮发现 9：点名结束过的会话还挂着它那件空任务；手机把有名任务并给它：空的被盖住、不出卡，宿主只收活会话的（`settleSession` 要 `canEnd`），这件一直留着。
  /// 有名的那件做完，盖不住了，那件空的又以"进行中"出现在看板上。
  @Test func 结束了的会话挂着空任务_并入有名任务再做完_空的不再出现() async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    let empty = try await devices.sessionWithItsTask(timing: clock)
    try await recorder.end(sessionID: "s1")
    try await devices.sync()

    let named = try await phone.store.createTask("修登录页")
    try await phone.store.bindSession("s1", to: named.id)
    try await devices.sync()
    #expect(try await devices.openTasks(of: "s1", on: phone).map(\.id) == [named.id])
    _ = try await phone.store.completeTask(named.id, stoppingBusy: false)
    try await devices.sync()

    for rig in [mac, phone] {
      let open = try await devices.openTasks(of: "s1", on: rig).map(\.id)
      #expect(!open.contains(empty), "盖住过的空任务又出现在看板上")
    }
  }

  /// 审查 review-sync 第五轮发现 8：两件都空（开会话那件与宿主补的那件都挂上了，例如旧版本写来的）：读取处不盖住任何一件，会话出两张卡。
  @Test func 一条会话挂着两件空任务_读取处只出一张() async throws {
    let empty = try await devices.sessionWithItsTask(timing: clock)
    let second = try await phone.store.createTask("占位")
    try await phone.store.bindSession("s1", to: second.id)
    try await phone.store.updateCard(second.id) { $0.body = "" }
    try await devices.sync()

    for rig in [mac, phone] {
      let open = try await devices.openTasks(of: "s1", on: rig)
      let counted = try await rig.store.taskCounts().values.reduce(0) { $0 + $1.open }
      let ids = open.map(\.id)
      #expect(open.count == 1 && counted == 1, "会话出了 \(open.count) 张卡、计 \(counted) 件：\(ids)，原来那件 \(empty)")
    }
  }
}
