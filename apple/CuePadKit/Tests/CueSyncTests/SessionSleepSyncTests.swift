import CueStore
import Foundation
import Synchronization
import Testing

@testable import CueSync

/// 规则 A 跨设备：别的设备只改卡，休眠由宿主收到卡之后自己判。
@Suite struct SessionSleepSyncTests {
  let clock = ManualTiming()
  let devices = try! HostAndPhone()
  var mac: Rig { devices.mac }
  var phone: Rig { devices.phone }

  @Test func 手机上点完成_宿主收到完成的卡后自己请休眠_手机不发结束() async throws {
    let handled = Mutex<[DeliveryRequest]>([])
    let executor = DeliveryExecutor(store: mac.store, hostID: "mac", timing: clock.timing, onIssue: { Issue.record("\($0)") }) { request, _ in
      handled.withLock { $0.append(request) }
      return .succeeded
    }
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "s1", state: .thinking, title: "会话")
    let task = try #require(try await mac.store.sessionOwners(["s1"])["s1"]?.task.id)
    try await mac.store.updateCard(task) { $0.body = "修登录页" }
    try await recorder.update(sessionID: "s1", state: .settled)
    try await devices.sync()
    try await executor.start()

    _ = try await phone.store.completeTask(task, stoppingBusy: true)
    #expect(try await phone.store.deliveryRequests().filter { $0.mode == .known(.end) }.isEmpty, "手机只改卡")
    try await devices.push(phone)
    try await devices.pull(mac)
    try await eventually("宿主收到完成后自己请随任务休眠并执行") { handled.withLock { $0.contains { $0.mode == .known(.end) } } }
    #expect(try await mac.store.deliveryRequests().allSatisfy { $0.status != .known(.failed) }, "没有一条判不过记成的失败")
    await executor.stop()
  }

  /// 审查（12-25）：会话在这台 Mac、Cue 在另一台值班。叫停的标记不能比会话停下的那一版晚到，否则 Cue 先被叫醒、又让它重跑。
  @Test func 他叫停的会话_停下与叫停的标记同一批到另一台() async throws {
    _ = try await devices.sessionWithItsTask(timing: clock)
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    try await mac.store.setTier(.full, of: "s1")
    clock.advance(.seconds(1))
    try await recorder.update(sessionID: "s1", state: .thinking, turnStartedAt: clock.now)
    try await devices.sync()
    let executor = DeliveryExecutor(store: mac.store, hostID: "mac", timing: clock.timing, onIssue: { Issue.record("\($0)") }) { _, _ in .succeeded }
    try await executor.start()
    let stop = try await mac.store.requestStop(of: SendTarget(kind: .piSession, name: "会话", ref: "s1"), on: "mac")
    try await eventually("停止请求办完") { try await mac.store.deliveryRequest(stop.id)?.status == .known(.succeeded) }
    await executor.stop()
    clock.advance(.seconds(1))
    try await recorder.update(sessionID: "s1", state: .settled)
    try await mac.store.writeTranscript(SessionTranscript(sessionID: "s1", messages: [], recap: Recap(lastPrompt: "跑", lastReply: "停了", answeredAt: clock.now)))
    try await devices.push(mac, [.live])
    try await devices.pull(phone)
    #expect(try await phone.store.sessionState("s1")?.state == .known(.settled), "前提：停下的那一版到了")
    #expect(try await phone.store.cueChanges(after: CueMarks(0)).changes.filter { $0.session?.sessionID == "s1" }.isEmpty)
  }

  /// 别的设备清空回收站（永久删除了那件事）同步到宿主：宿主看到卡被清除，当场点名结束它名下手上再没事的活会话。
  @Test func 手机上清空回收站_宿主收到清除后点名结束那条会话() async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "s1", state: .thinking, title: "会话")
    let task = try #require(try await mac.store.sessionOwners(["s1"])["s1"]?.task.id)
    try await mac.store.updateCard(task) { $0.body = "修登录页" }
    try await devices.sync()

    try await phone.store.trashCard(task)
    try await phone.store.emptyTrash()
    #expect(try await phone.store.deliveryRequests().filter { $0.mode == .known(.end) }.isEmpty, "手机只改卡")
    try await devices.push(phone)
    try await devices.pull(mac)
    #expect(try await mac.store.card(task) == nil)
    #expect(try await mac.store.deliveryRequests(toSession: "s1").compactMap(\.end) == [.explicit])
  }

  /// 审查 review-life 第七轮发现 2 的跨设备那一种：手机把项目放进回收站、马上清除，宿主一次收到（卡直接没了）。那条只挂着宿主补的空任务、
  /// 闲着的会话原来被当成"从没挂过任务"，补一件到默认项目、留着。现在当场点名结束，不补。
  @Test func 手机清除项目_宿主一次收到_只挂着补的空任务的会话点名结束_不补到默认项目() async throws {
    let project = try await mac.store.createProject(name: "发布", color: "#000000")
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "s1", state: .settled, title: "会话", projectID: project.id, hosted: true)
    #expect(try await mac.store.sessionOwners(["s1"])["s1"] != nil, "前提：宿主补了一件空任务")
    try await devices.sync()
    try await phone.store.trashProject(project.id)
    try await phone.store.purgeProject(project.id)
    try await devices.push(phone)
    try await devices.pull(mac)
    #expect(try await mac.store.deliveryRequests(toSession: "s1").compactMap(\.end) == [.explicit])
    #expect(try await mac.store.sessionOwners(["s1"])["s1"] == nil, "不补到默认项目")
  }

  /// 第九轮 L1，说话的那台数据旧：手机还不知道那件事已交给别的会话（以为 x 还挂着它），对 x 不带卡说话、不建任务。
  /// 宿主收到后按"交走之后他又说过话"判它自成一件事：在用（有话在路上）就补一件，作罢正要的随任务休眠。
  @Test func 手机数据旧_交走之后对原会话说话没建任务_宿主按他说过话补一件() async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    let task = try await mac.store.createTask("修登录")
    for id in ["x", "y"] { try await recorder.update(sessionID: id, state: .settled, title: id, hosted: true) }
    try await mac.store.bindSession("x", to: task.id)
    try await devices.sync()
    try await mac.store.bindSession("y", to: task.id)
    #expect(try await mac.store.deliveryRequests(toSession: "x").contains { $0.mode == .known(.end) }, "前提：交走后 x 闲着，宿主请它休眠")
    await nextMillisecond()

    let said = try await phone.store.requestDelivery("顺便看下注册页", to: SendTarget(kind: .piSession, name: "x", ref: "x"), on: "mac")
    #expect(said.cardID == nil, "手机以为 x 还挂着那件：不建")
    try await devices.sync()
    let own = try await mac.store.sessionOwners(["x"])["x"]?.task
    #expect(own?.body.isEmpty == true && own?.id != task.id, "宿主补一件")
    #expect(try await mac.store.deliveryRequests(toSession: "x").filter { $0.mode == .known(.end) }.isEmpty, "正要的随任务休眠作罢")
  }

  /// 审查 review-life 第七轮（复核）：手机上解绑（"离开"的记号随同一次写入同步过去）：宿主那条会话早先做完过旧事、正在问他：补一件，不休眠。
  @Test func 手机解绑_宿主那条会话正在问他_它早先做完过旧事_补一件不休眠() async throws {
    let phone = devices.phone.store, mac = devices.mac.store
    let recorder = StateRecorder(store: mac, hostID: "mac")
    let old = try await mac.createTask("旧事")
    let task = try await mac.createTask("修登录")
    try await recorder.update(sessionID: "x", state: .settled, title: "x", hosted: true)
    try await mac.bindSession("x", to: old.id)
    try await mac.setStatus(old.id, .done)
    try await mac.bindSession("x", to: task.id)
    try await recorder.update(sessionID: "x", state: .waitingForUser, question: Question(promptID: "p-1", kind: .confirm, text: "先修哪一个？"))
    try await devices.sync()
    try await phone.unbindSession(from: task.id)
    try await devices.sync()
    let ends = try await mac.deliveryRequests(toSession: "x").filter { $0.mode == .known(.end) }
    #expect(ends.isEmpty, "x 正在问他，被请随任务休眠")
    #expect(try await mac.sessionOwners(["x"])["x"]?.task.body.isEmpty == true, "在用：补一件")
  }

  /// 审查 review-life 第九轮发现 1 的另一条路：手机把有名任务挂到正在干活的 s1 上并做完，宿主补的那件空任务还没推出去（这台没开 iCloud、
  /// 或推送前那几秒；这里去掉它的同步记录来模拟）。宿主拉到后收那件空的：原来从没上传过的直接清除，被当成他永久删除，当场点名结束
  /// 正在干活的 s1。现在走回收站：不打断这一轮，这一轮跑完按"最近离开它的是做完的那件"休眠。
  @Test func 手机挂上有名任务并做完_宿主补的那件还没推出去_收它不打断正在干活的会话() async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    let empty = try await devices.sessionWithItsTask(timing: clock)
    try RawDB(mac.fixture.url).exec("DELETE FROM syncRecords WHERE recordName = '\(empty.uuidString.lowercased())'")
    try await recorder.update(sessionID: "s1", state: .thinking)
    let named = try await phone.store.createTask("修登录页")
    try await phone.store.bindSession("s1", to: named.id)
    _ = try await phone.store.completeTask(named.id, stoppingBusy: false)
    try await devices.push(phone)
    try await devices.pull(mac)
    let ends = { try await self.mac.store.deliveryRequests().filter { $0.mode == .known(.end) && $0.target.ref == "s1" } }
    #expect(try await mac.store.card(empty)?.deletedAt != nil, "宿主收了空的那件")
    #expect(try await !mac.store.trashedCards().contains { $0.id == empty }, "不是他删的：回收站不列")
    #expect(try await ends().isEmpty, "在干活：不当场结束")
    try await recorder.update(sessionID: "s1", state: .settled)
    #expect(try await ends().count == 1, "这一轮跑完：随做完的那件休眠")
  }

  /// 审查 review-sync 第九轮指出没有用例守着：他说过话的记号（`Mark.spokenTo`）同步来时，宿主再判那条会话。事交走后会话停下来问他，
  /// 宿主按"事已离开、他没再说过话"请它休眠；随后记号到了（与那句话分两批到、话那一批先办完的那种先后，这里只同步记号）：
  /// 它自成一件事，在问他、在用，补一件，随任务休眠作罢。
  @Test func 他说过话的记号同步来_宿主再判_事交走后在问他的会话不休眠() async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    let task = try await mac.store.createTask("修登录页")
    for id in ["s1", "s2"] { try await recorder.update(sessionID: id, state: .settled, title: id, hosted: true) }
    try await mac.store.bindSession("s1", to: task.id)
    try await recorder.update(sessionID: "s1", state: .thinking)
    try await mac.store.bindSession("s2", to: task.id)
    try await recorder.update(sessionID: "s1", state: .waitingForUser, question: Question(promptID: "p", kind: .confirm, text: "要运行 npm test，允许吗？"))
    let ends = { try await self.mac.store.deliveryRequests().filter { $0.mode == .known(.end) && $0.target.ref == "s1" && $0.isOpen } }
    #expect(try await ends().count == 1, "前提：事已交走、他没再说过话，停下来问他也休眠")
    try await devices.sync()

    clock.advance(.seconds(1))
    try await phone.store.mark(.spokenTo("s1"))
    try await devices.sync()
    #expect(try await ends().isEmpty, "他说过话：它自成一件事，在问他，不休眠")
    #expect(try await mac.store.sessionOwners(["s1"])["s1"]?.task.body.isEmpty == true, "补一件")
  }
}
