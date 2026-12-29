import CueStore
import Foundation
import Testing

@testable import CueSync

/// 规则 2 跨设备：活着、没任务的会话由宿主补任务；对一条没有任务的已结束会话说话，说话的那台在同一次写入里建那件（与开新会话同一个例外）。
@Suite struct SessionFillSyncTests {
  let clock = ManualTiming()
  let devices = try! HostAndPhone()
  var mac: Rig { devices.mac }
  var phone: Rig { devices.phone }

  /// 审查 review-sync 发现 2：两边各建一件、各按自己的数据收掉多余的，窗口里一件不剩、起的名字也没了。
  /// 第八轮 2 之后：手机对没有任务的已结束会话说话，同一次写入建一件、挂这条会话；宿主叫醒它时不再补。手机给这件起名，两边都只有这一件、名字留着。
  @Test func 手机对没任务的已结束会话说话_同次写入建一件_宿主叫醒时不再补_两边只有这一件且名字留着() async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "s1", state: .ended, title: "旧会话")
    try await devices.sync()

    let said = try await phone.store.requestDelivery("再看看", to: SendTarget(kind: .piSession, name: "旧会话", ref: "s1"), on: "mac")
    let task = try #require(try await phone.store.sessionOwners(["s1"])["s1"]?.task.id, "说话的那台同次写入建一件")
    #expect(said.cardID == task)
    try await devices.sync()
    try await recorder.update(sessionID: "s1", state: .thinking)
    #expect(try await devices.openTasks(of: "s1", on: mac).map(\.id) == [task], "宿主叫醒时不再补")

    try await phone.store.updateCard(task) { $0.body = "修登录页" }
    try await devices.sync()
    for rig in [mac, phone] {
      #expect(try await devices.openTasks(of: "s1", on: rig).map(\.body) == ["修登录页"])
    }
  }

  /// 第八轮 2：Mac 不在线时对一条没有任务的已结束会话说话，看板与侧栏上当场有这件事（进行中、项目里计一件）；话没送到，它仍在，是那句话的落点。
  /// 最近那件做完、仍挂着它的（可重开：重开那件）、带卡说话的不建。
  @Test func Mac不在线时对没任务的已结束会话说话_看板与侧栏上当场有这件事_没送到仍在() async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "s1", state: .ended, title: "旧会话")
    try await recorder.update(sessionID: "had", state: .thinking, title: "有过任务")
    let former = try #require(try await mac.store.sessionOwners(["had"])["had"]?.task.id)
    try await mac.store.updateCard(former) { $0.body = "迁移脚本" }
    try await mac.store.setStatus(former, .done)
    try await recorder.end(sessionID: "had")
    let named = try await mac.store.createTask("修登录页")
    try await devices.sync()

    let said = try await phone.store.requestDelivery("接着做", to: SendTarget(kind: .piSession, name: "旧会话", ref: "s1"), on: "mac")
    let open = try await devices.openTasks(of: "s1", on: phone)
    #expect(open.count == 1 && open.first?.status == .inProgress, "看板上当场有这件事：\(open.map(\.id))")
    #expect(try await phone.store.taskCounts(in: Project.defaultID).open == 2, "侧栏里项目把这一件也计上")
    _ = try await phone.store.requestDelivery("再试", to: SendTarget(kind: .piSession, name: "有过任务", ref: "had"), on: "mac")
    _ = try await phone.store.requestDelivery("用这件", to: SendTarget(kind: .piSession, name: "旧会话", ref: "s1"), on: "mac", card: named.id)
    #expect(try await devices.openTasks(of: "had", on: phone).map(\.id) == [former], "最近那件做完、仍挂着：重开它，不建")
    #expect(try await devices.openTasks(of: "s1", on: phone).map(\.id) == open.map(\.id), "带卡说话的不再建")

    try await devices.sync()
    let executor = DeliveryExecutor(store: mac.store, hostID: "mac", onIssue: { Issue.record("\($0)") }) { _, _ in .failed(ShownText("Pi 已经退出")) }
    try await executor.start()
    let saidID = said.id
    _ = try await eventually(mac.store, { try $0.deliveryRequest(saidID)?.status }) { $0 == .known(.failed) }
    await executor.stop()
    try await devices.sync()
    for rig in [mac, phone] {
      #expect(try await devices.openTasks(of: "s1", on: rig).map(\.id).contains(try #require(open.first?.id)), "没送到，这件仍在")
    }
  }

  /// 第八轮 2：两台各对同一条没有任务的已结束会话说话（各建了一件），宿主留一件收一件。
  @Test func 两台各对没任务的已结束会话说话_各建一件_宿主留一件() async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "s1", state: .ended, title: "旧会话")
    try await devices.sync()

    let target = SendTarget(kind: .piSession, name: "旧会话", ref: "s1")
    _ = try await phone.store.requestDelivery("看看日志", to: target, on: "mac")
    _ = try await mac.store.requestDelivery("跑一下测试", to: target, on: "mac")
    try await devices.sync()
    try await devices.sync()
    for rig in [mac, phone] {
      #expect(try await devices.openTasks(of: "s1", on: rig).count == 1)
    }
  }

  /// 第八轮 2：没送到的那句被划掉，为它建的空任务一起删；再说一句，再建一件。`sameMoment`：划掉与再说落在同一毫秒（界面上"重发"就是
  /// 一个动作里先撤回、再说）。原来"他在事离开之后说的"要说话的时刻严格晚于离开的时刻，同一毫秒时这句被当成离开之前的，不建那件；
  /// 用系统时钟跑约三分之一落在同一毫秒。两台用同一只手动的钟，两种都是确定的。
  @Test(arguments: [false, true])
  func 划掉没送到的那句_为它建的空任务一起删_再说再建(sameMoment: Bool) async throws {
    let clock = ManualTiming()
    let devices = try HostAndPhone(timing: clock.timing)
    let (mac, phone) = (devices.mac, devices.phone)
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "s1", state: .ended, title: "旧会话")
    try await devices.sync()
    let target = SendTarget(kind: .piSession, name: "旧会话", ref: "s1")
    let said = try await phone.store.requestDelivery("接着做", to: target, on: "mac")
    let task = try #require(said.cardID)
    try await devices.sync()
    let executor = DeliveryExecutor(store: mac.store, hostID: "mac", onIssue: { Issue.record("\($0)") }) { _, _ in .failed(ShownText("Pi 已经退出")) }
    try await executor.start()
    let saidID = said.id
    _ = try await eventually(mac.store, { try $0.deliveryRequest(saidID)?.status }) { $0 == .known(.failed) }
    await executor.stop()
    try await devices.sync()

    #expect(try await phone.store.withdrawFailedDelivery(said.id))
    #expect(try await phone.store.card(task)?.deletedAt != nil, "没用上，一起删")
    #expect(try await devices.openTasks(of: "s1", on: phone).isEmpty)
    if !sameMoment { clock.advance(.milliseconds(1)) }
    let again = try await phone.store.requestDelivery("再试一次", to: target, on: "mac")
    #expect(again.cardID != nil && again.cardID != task)
    #expect(try await devices.openTasks(of: "s1", on: phone).map(\.id) == [again.cardID].compactMap(\.self))
  }

  /// Mac 上点了完成，手机还没拉到就不带卡对会话说话，两步落在同一毫秒：Mac 领取这句话时重开那件（只重开说话之前做完的，同一毫秒算之前，
  /// 与上面"划掉之后再说"同一个认法）。`sameMoment` 为 false 是对照：完成晚一毫秒，是他说完话又点的完成，不重开。
  @Test(arguments: [true, false])
  func Mac完成与手机对会话说话落在同一毫秒_Mac领取时重开那件(sameMoment: Bool) async throws {
    let clock = ManualTiming()
    let devices = try HostAndPhone(timing: clock.timing)
    let (mac, phone) = (devices.mac, devices.phone)
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "s1", state: .settled, title: "修登录")
    let task = try await mac.store.createTask("修登录")
    try await mac.store.bindSession("s1", to: task.id)
    try await devices.sync()

    let said = try await phone.store.requestDelivery("登录后还是白屏", to: SendTarget(kind: .piSession, name: "修登录", ref: "s1"), on: "mac")
    if !sameMoment { clock.advance(.milliseconds(1)) }
    try await mac.store.setStatus(task.id, .done)
    try await devices.push(phone)
    try await devices.pull(mac)
    let executor = DeliveryExecutor(store: mac.store, hostID: "mac", onIssue: { Issue.record("\($0)") }) { _, _ in .succeeded }
    try await executor.start()
    let saidID = said.id
    _ = try await eventually(mac.store, { try $0.deliveryRequest(saidID)?.status }) { $0 == .known(.succeeded) }
    await executor.stop()
    let status = try await mac.store.card(task.id)?.status
    #expect(status == (sameMoment ? .inProgress : .done), "\(String(describing: status))")
  }

  /// 审查 review-sync 发现 3：删掉任务时会话正有一句话在路上，删掉的事不能以一件没名字的任务换个编号回到进行中；话送完、这一轮答完就随任务休眠。
  @Test func 删掉任务时有话在路上_删掉的事不以空任务回来_话送完答完随任务休眠() async throws {
    let executor = DeliveryExecutor(store: mac.store, hostID: "mac", timing: clock.timing, onIssue: { Issue.record("\($0)") }) { _, _ in .succeeded }
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "s1", state: .thinking, title: "修登录页")
    let task = try #require(try await mac.store.sessionOwners(["s1"])["s1"]?.task.id)
    try await mac.store.updateCard(task) { $0.body = "修登录页" }
    try await recorder.update(sessionID: "s1", state: .settled)
    let said = try await mac.store.requestDelivery("再跑一遍测试", to: SendTarget(kind: .piSession, name: "修登录页", ref: "s1"), on: "mac")
    try await mac.store.trashCard(task)
    try await recorder.update(sessionID: "s1", state: .thinking)
    let back = try await devices.openTasks(of: "s1", on: mac)
    #expect(back.isEmpty, "删掉的事换成一件没名字的又出现了：\(back.map(\.id))")

    try await executor.start()
    let saidID = said.id
    _ = try await eventually(mac.store, { try $0.deliveryRequest(saidID)?.status }) { $0 == .known(.succeeded) }
    clock.advance(.milliseconds(1))
    try await recorder.update(sessionID: "s1", state: .settled)
    let ending = try await mac.store.deliveryRequests().contains { $0.mode == .known(.end) && $0.target.ref == "s1" }
    #expect(ending, "任务删了、话也送完了，会话该随任务休眠")
    await executor.stop()
  }

  /// 审查 review-sync 第七轮（复核）：旧数据的手机并入有名任务，宿主解绑多出来的一件：会话仍挂着留下的那件，不因为"被解绑"再补一件空任务，
  /// 几轮同步后卡数不变。
  @Test func 宿主解绑多出来的有名任务之后_不补空任务_几轮同步后不来回() async throws {
    let empty = try await devices.sessionWithItsTask(timing: clock)
    try await mac.store.updateCard(empty) { $0.body = "重构登录" }
    try await devices.push(mac)
    let other = try await phone.store.createTask("修登录页")
    try await phone.store.bindSession("s1", to: other.id)
    try await devices.sync()
    let settled = try await mac.store.tasks(.todo, .inProgress).flatMap(\.tasks).count

    for _ in 0..<3 { try await devices.sync() }
    let open = try await devices.openTasks(of: "s1", on: mac)
    let all = try await mac.store.tasks(.todo, .inProgress).flatMap(\.tasks)
    #expect(open.count == 1 && all.count == settled && all.count == 2, "会话挂着 \(open.map(\.body))，看板上 \(all.map(\.body))")
  }

  /// 审查 review-sync 第九轮（复核）：手机对没任务的已结束会话说话、同次建了那件；话没送到；Mac 上他给那件起了名；手机还没拉到名字就
  /// 划掉那句话（连带删那件）：名字留着（有内容的赢）。
  @Test(arguments: [false, true])
  func 说话时建的那件_Mac起了名_手机还没拉到就划掉那句_名字留着(macPushesFirst: Bool) async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "s1", state: .ended, title: "旧会话")
    try await devices.sync()
    let said = try await phone.store.requestDelivery("接着做", to: SendTarget(kind: .piSession, name: "旧会话", ref: "s1"), on: "mac")
    let task = try #require(said.cardID)
    try await devices.sync()
    let executor = DeliveryExecutor(store: mac.store, hostID: "mac", onIssue: { Issue.record("\($0)") }) { _, _ in .failed(ShownText("Pi 已经退出")) }
    try await executor.start()
    let saidID = said.id
    _ = try await eventually(mac.store, { try $0.deliveryRequest(saidID)?.status }) { $0 == .known(.failed) }
    await executor.stop()
    try await devices.sync()

    try await mac.store.updateCard(task) { $0.body = "修登录页" }
    if macPushesFirst { try await devices.push(mac) }
    #expect(try await phone.store.withdrawFailedDelivery(said.id))
    #expect(try await phone.store.card(task)?.deletedAt != nil, "前提：手机按它的数据删了那件")
    try await devices.push(phone)
    try await devices.sync()

    for (name, rig) in [("mac", mac), ("phone", phone)] {
      let card = try await rig.store.card(task)
      #expect(card?.body == "修登录页" && card?.deletedAt == nil, "\(name)：他起的名字没了：\(String(describing: card))")
    }
  }

  /// 审查 review-sync 第九轮发现 6：Mac 不在线时，手机与 iPad 各对同一条没有任务的已结束会话说话、各建一件。宿主回来后留下的，就是宿主
  /// 回来之前读取处（`sessionOwners`）挑的那件。
  /// 接受（第十轮）：宿主回来之前两台看板上都是两件（同名）。
  @Test func Mac不在线时两台各对已结束会话说话_宿主回来前看板上只一件_留下的就是读取处挑的那件() async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "s1", state: .ended, title: "旧会话")
    let ipad = try Rig(timing: .system, host: nil)
    try await devices.sync()
    try await devices.pull(ipad)

    let target = SendTarget(kind: .piSession, name: "旧会话", ref: "s1")
    _ = try await phone.store.requestDelivery("看看日志", to: target, on: "mac")
    await nextMillisecond()
    _ = try await ipad.store.requestDelivery("跑一下测试", to: target, on: "mac")
    try await devices.push(phone)
    try await devices.push(ipad)
    try await devices.pull(phone)
    try await devices.pull(ipad)

    let picked = try await phone.store.sessionOwners(["s1"])["s1"]?.task.id
    var counts: [(String, Int)] = []
    for (name, rig) in [("phone", phone), ("ipad", ipad)] { counts.append((name, try await devices.openTasks(of: "s1", on: rig).count)) }
    withKnownIssue("接受：两台各建一件，宿主回来之前两台看板上都是两件") {
      for (name, count) in counts { #expect(count == 1, "\(name)：宿主回来之前看板上有 \(count) 件") }
    }
    try await devices.sync()
    try await devices.pull(ipad)
    let kept = try await devices.openTasks(of: "s1", on: mac).map(\.id)
    #expect(kept == [picked].compactMap(\.self), "宿主留下 \(kept)，读取处原先挑的 \(String(describing: picked))")
  }

  /// 手机离线时对拖回待办那件的会话说了一句（那件随之开始），Mac 上他随后点了完成，或又拖回待办：晚到的旧话不把它改回进行中。
  @Test(arguments: [TaskMark.done, .todo]) func 对待办那件的会话说的话晚到_不盖掉他之后点的(later: TaskMark) async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac")
    try await recorder.update(sessionID: "x", state: .settled, title: "x", hosted: true)
    let task = try await mac.store.createTask("修登录")
    try await mac.store.bindSession("x", to: task.id)
    try await devices.sync()
    try await phone.store.setStatus(task.id, .todo)
    _ = try await phone.store.requestDelivery("接着做", to: SendTarget(kind: .piSession, name: "x", ref: "x"), on: "mac")
    #expect(try await phone.store.card(task.id)?.status == .inProgress)
    await nextMillisecond()
    try await mac.store.setStatus(task.id, later)
    try await devices.sync()
    for rig in [mac, phone] { #expect(try await rig.store.card(task.id)?.status == (later == .done ? .done : .todo)) }
  }
}
