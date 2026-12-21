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

  /// 第八轮 1：会话一活起来宿主就补了空任务；手机离线时把有名任务挂上、马上做完，两件事一起到宿主。有名的那件已做完，空的照样被它盖住：
  /// 手机上当场不出卡，宿主收进回收站（会话活着、结束了都收），会话按"最近离开它的是做完的那件"归位：停下问他时重开的是做完的那件。
  @Test(arguments: [false, true]) func 手机离线挂上有名任务又做完_一起到宿主_空的照收(ended: Bool) async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    let empty = try await devices.sessionWithItsTask(timing: clock)
    if ended { try await recorder.end(sessionID: "s1") }
    try await devices.sync()

    let named = try await phone.store.createTask("修登录页")
    try await phone.store.bindSession("s1", to: named.id)
    _ = try await phone.store.completeTask(named.id, stoppingBusy: false)
    #expect(try await devices.openTasks(of: "s1", on: phone).isEmpty, "有名的那件做完了，空的仍被它盖住")
    try await devices.sync()

    for rig in [mac, phone] {
      let open = try await devices.openTasks(of: "s1", on: rig).map(\.id)
      #expect(open.isEmpty, "盖住的空任务还在：\(open)")
    }
    #expect(try await mac.store.card(empty)?.deletedAt != nil, "宿主把空的收进回收站")
    guard !ended else { return }
    let sleeping = try await mac.store.deliveryRequests().contains { $0.mode == .known(.end) && $0.target.ref == "s1" }
    #expect(sleeping, "手上只有做完的事，随之休眠")
    try await recorder.update(sessionID: "s1", state: .waitingForUser, question: Question(promptID: "p", kind: .confirm, text: "还要改吗？"))
    #expect(try await devices.openTasks(of: "s1", on: mac).map(\.id) == [named.id], "收掉的空任务不算离开它的那件：重开做完的那件")
  }

  /// 第八轮 1，"挂过"那一半：手机离线时把有名任务挂上、又交给别的会话，一起到宿主：原会话上的空任务照收，会话随交走休眠。
  @Test func 手机离线挂上有名任务又交给别的会话_一起到宿主_原会话的空任务照收() async throws {
    let empty = try await devices.sessionWithItsTask(timing: clock)
    _ = try await devices.sessionWithItsTask("s2", timing: clock)
    let named = try await phone.store.createTask("修登录页")
    try await phone.store.bindSession("s1", to: named.id)
    try await phone.store.bindSession("s2", to: named.id)
    try await devices.sync()

    for rig in [mac, phone] {
      let open = try await devices.openTasks(of: "s1", on: rig).map(\.id)
      #expect(open.isEmpty, "交走之后原会话上的空任务还在：\(open)")
    }
    #expect(try await mac.store.card(empty)?.deletedAt != nil)
    let sleeping = try await mac.store.deliveryRequests().contains { $0.mode == .known(.end) && $0.target.ref == "s1" }
    #expect(sleeping, "那件交走了，原会话随之休眠")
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

  /// 审查 review-life 第十轮发现 1："不是他删的"原来两处在认：回收站认收的那一刻记下的 Mark.collected；去向（`latestDeparture`）认此刻
  /// 会话是不是自成一件事。手机挂上有名任务、推上去，随即解绑（或交走后又对原会话说话），后两步还没推上去，宿主先收到挂上、收了补的那件；
  /// 后两步到了，会话又自成一件事，收掉的那件成了"最近离开它的、他删的那件"：没补，停下来问他时被请休眠。现在去向也认那个记号。
  /// 会话在干活：解绑的按规则 5 补一件；交走后他又说话的按 7b 补一件；停下来问他不休眠。`beforeCollect` 为 false 是对照（后两步晚于宿主收）。
  @Test(arguments: ["解绑", "交走后又对它说话"], [true, false])
  func 手机挂上有名任务又马上解绑或交走后说话_宿主收空任务夹在中间_会话照旧自成一件事(how: String, beforeCollect: Bool) async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "s1", state: .thinking, title: "会话")
    let empty = try #require(try await mac.store.sessionOwners(["s1"])["s1"]?.task.id, "前提：宿主补了一件")
    try await recorder.update(sessionID: "s2", state: .settled, title: "另一条")
    try await devices.sync()

    let named = try await phone.store.createTask("修登录页")
    try await phone.store.bindSession("s1", to: named.id)
    try await devices.push(phone)
    let phoneSteps = {
      await nextMillisecond()
      if how == "解绑" {
        try await phone.store.unbindSession(from: named.id)
      } else {
        try await phone.store.bindSession("s2", to: named.id)
        await nextMillisecond()
        _ = try await phone.store.requestDelivery("顺便看下注册页", to: SendTarget(kind: .piSession, name: "会话", ref: "s1"), on: "mac")
      }
      await nextMillisecond()
    }
    if beforeCollect { try await phoneSteps() }
    try await devices.pull(mac)
    #expect(try await mac.store.card(empty)?.deletedAt != nil, "前提：宿主收到挂上，把补的那件收进回收站")
    #expect(try await !mac.store.trashedCards().contains { $0.id == empty }, "前提：回收站认它不是他删的")
    if !beforeCollect { try await phoneSteps() }
    try await devices.push(phone)
    try await devices.pull(mac)

    let open = try await devices.openTasks(of: "s1", on: mac)
    #expect(open.count == 1, "s1 在干活、自成一件事：该补一件；收掉的那件被当成最近离开它的、他删的那件，没补")
    try await recorder.update(
      sessionID: "s1", state: .waitingForUser, question: Question(promptID: "p-r10", kind: .confirm, text: "要运行 npm test，允许吗？"))
    let sleeping = try await mac.store.deliveryRequests(toSession: "s1").filter { $0.mode == .known(.end) && $0.isOpen }
    #expect(sleeping.isEmpty, "停下来问他：被请随任务休眠")
  }
}
