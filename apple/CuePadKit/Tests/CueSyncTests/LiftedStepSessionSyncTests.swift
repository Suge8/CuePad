import CloudKit
@testable import CueStore
import CueTestSupport
import Foundation
import Testing

@testable import CueSync

/// 提到上层的那一步带着会话：在挂着会话的任务下面加一步时，会话的绑定交给那一步（`settle` 的交接）。父任务删了、那一步提上去之后，
/// 会话只挂一件没做完的事，归属与他挂上的那件一致。
@Suite struct LiftedStepSessionSyncTests {
  let clock = ManualTiming()
  let devices = try! HostAndPhone()
  var mac: Rig { devices.mac }
  var phone: Rig { devices.phone }

  /// 审查 review-sync 第十一轮：那一步带着会话：会话挂在有名任务上，手机离线时在它下面加了一步（会话交给那一步），Mac 上他删了这件任务。
  /// 提上去之后会话只挂一件没做完的事，两台看到的是同一件。
  @Test func 会话的任务被删_手机在它下面加的一步带着会话_提上去后会话只挂一件且两台一样() async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "s1", state: .thinking, title: "会话")
    let task = try await mac.store.createTask("修登录页")
    try await mac.store.bindSession("s1", to: task.id)
    try await recorder.update(sessionID: "s1", state: .settled)
    try await devices.sync()
    let step = try await phone.store.createTask("先复现", under: task.id)
    let handed = try await phone.store.card(step.id)?.piSessionID
    await nextMillisecond()
    try await mac.store.trashCard(task.id)
    try await devices.push(mac)
    try await devices.pull(phone)
    try await devices.sync()
    try await devices.sync()
    var owners: [UUID?] = []
    for (name, rig) in [("mac", mac), ("phone", phone)] {
      let open = try await devices.openTasks(of: "s1", on: rig).map(\.id)
      owners.append(try await rig.store.sessionOwners(["s1"])["s1"]?.task.id)
      #expect(open.count <= 1, "\(name)：会话挂着 \(open.count) 件没做完的事")
      #expect(try await rig.store.card(step.id)?.parentID == nil, "\(name)：那一步不在上层")
    }
    #expect(owners[0] == owners[1], "两台认的会话归属不同：\(owners)；手机加一步时会话交给了它：\(handed == "s1")")
  }

  /// 手机点开始、随即加了一步：开工请求、卡、那一步以任意先后到 Mac，会话在请求到了之后的任一刻登记。会话都归那一步，两台一样，不多出空任务。
  @Test(arguments: [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]], [1, 2, 3])
  func 手机开工后加了一步_三样以任意先后到_会话都归那一步(order: [Int], registersAfter: Int) async throws {
    guard let position = order.firstIndex(of: 0), position < registersAfter else { return }
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    let task = try await phone.store.createTask("修登录")
    try await devices.sync()
    let start = try await phone.store.requestLaunch(LaunchRequest(project: Project.defaultID, prompt: nil, token: "t"), title: "x", on: "mac", card: task.id)
    let step = try await phone.store.createTask("先复现", under: task.id)
    var records: [CKRecord] = []
    for lane in Lane.allCases {
      let batch = try await phone.coordinator.nextBatch(lane, limit: .max)
      records += batch.saves
      _ = await phone.coordinator.sent(await devices.cloud.upload(saving: batch.saves, deleting: batch.deletes), for: batch)
    }
    let ids = [start.id, task.id, step.id].map { $0.uuidString.lowercased() }
    for (arrived, index) in order.enumerated() {
      try await mac.coordinator.pulled([try #require(records.first { $0.recordID.recordName == ids[index] })], [])
      if arrived + 1 == registersAfter { try await recorder.update(sessionID: "x", state: .thinking, title: "x", launchToken: "t", hosted: true) }
    }
    try await devices.sync()
    func open(_ rig: Rig) async throws -> [Card] { try await rig.store.tasks(.todo, .inProgress).flatMap(\.tasks) }
    let settled = try await [open(mac), open(phone)]
    for tasks in settled {
      #expect(tasks.map(\.id) == [task.id, step.id], "多出一件空任务：\(tasks.map(\.body))")
      #expect(tasks.map(\.piSessionID) == [nil, "x"] && tasks.allSatisfy { $0.status == .inProgress })
    }
    #expect(settled[0] == settled[1], "两台不同")
    try await devices.sync()
    let again = try await [open(mac), open(phone)]
    #expect(again == settled, "静止之后又改写")
  }

  /// 审查（12-26）：手机点开始、加一步、又给那一步另开会话；Mac 先登记上任务的那条，那一步和它自己的开工请求才到。
  @Test func 任务的会话先登记上_正另开会话的那一步才到_那一步归自己开的那条() async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    let task = try await phone.store.createTask("修登录")
    try await recorder.update(sessionID: "old", state: .settled, title: "旧会话", hosted: true)
    try await devices.sync()
    try await phone.store.bindSession("old", to: task.id)
    try await phone.store.unbindSession(from: task.id)
    func launch(_ id: String, _ card: UUID) async throws {
      _ = try await phone.store.requestLaunch(LaunchRequest(project: Project.defaultID, prompt: nil, token: id), title: id, on: "mac", card: card)
    }
    try await launch("x", task.id)
    try await devices.sync()
    let step = try await phone.store.createTask("先复现", under: task.id)
    try await launch("y", step.id)
    try await recorder.update(sessionID: "x", state: .thinking, title: "x", launchToken: "x", hosted: true)
    #expect(try await mac.store.card(task.id)?.piSessionID == "x", "前提：任务的会话先登记上")
    try await devices.sync()
    try await recorder.update(sessionID: "y", state: .thinking, title: "y", launchToken: "y", hosted: true)
    try await devices.sync()
    try await devices.sync()
    #expect(try await [mac.store.card(step.id)?.piSessionID, phone.store.card(step.id)?.piSessionID] == ["y", "y"])
  }

  /// 审查（12-27）：一台上把有自己会话的卡拖成手上那一步，任务的会话自成一件事，又去做完了别的，之后还改过那一步的字；
  /// 另一台晚收到那一步，把同一次交接又做了一遍。
  /// 会话的去向仍是它做完的那件：不多补一件，停下就休眠。
  @Test(arguments: [false, true]) func 另一台晚收到拖来的那一步_不盖过会话后来做完的那件(hostLate: Bool) async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    let (acting, late) = hostLate ? (phone, mac) : (mac, phone)
    let task = try await mac.store.createTask("部署"), step = try await mac.store.createTask("检查权限")
    for (id, card) in [("x", task), ("y", step)] {
      try await recorder.update(sessionID: id, state: .thinking, title: id, hosted: true)
      try await mac.store.bindSession(id, to: card.id)
    }
    try await devices.sync()
    await nextMillisecond()
    try await acting.store.moveCard(step.id, to: .under(task.id), after: nil)
    let next = try await acting.store.createTask("整理说明")
    try await acting.store.bindSession("x", to: next.id)
    await nextMillisecond()
    try await acting.store.setStatus(next.id, .done)
    await nextMillisecond()
    try await acting.store.updateCard(step.id) { $0.body = "检查线上权限" }
    var records: [CKRecord] = []
    for lane in Lane.allCases {
      let batch = try await acting.coordinator.nextBatch(lane, limit: .max)
      records += batch.saves
      _ = await acting.coordinator.sent(await devices.cloud.upload(saving: batch.saves, deleting: batch.deletes), for: batch)
    }
    await nextMillisecond()
    try await late.coordinator.pulled(records.filter { $0.recordID == acting.recordID(step.id) }, [])
    #expect(try await late.store.card(task.id)?.piSessionID == nil, "前提：又交接了一遍")
    for _ in 0..<2 { try await devices.sync() }
    #expect(try await devices.openTasks(of: "x", on: mac).isEmpty)
    try await recorder.update(sessionID: "x", state: .settled)
    #expect(try await mac.store.deliveryRequests(toSession: "x").contains { $0.mode == .known(.end) && $0.isOpen })
  }

  /// 审查 review-sync 第十一轮：宿主收空任务时手机正在它下面加一步（规则收口后那一步提到上层，不再救回那件）。那一步带着会话（加一步时会话交给了它），
  /// 宿主绑上的有名任务是用户刚交给会话的：会话仍归用户交的那件，不被提上来的那一步顶掉。
  @Test func 宿主收空任务时手机正给它加一步_提上来的那一步不顶掉用户刚交给会话的那件() async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "s1", state: .thinking, title: "会话")
    try await recorder.update(sessionID: "s1", state: .settled)
    let empty = try #require(try await mac.store.sessionOwners(["s1"])["s1"]?.task.id)
    try await devices.sync()
    let step = try await phone.store.createTask("先复现", under: empty)
    await nextMillisecond()
    let named = try await mac.store.createTask("登录页白屏")
    try await mac.store.bindSession("s1", to: named.id)
    try await devices.sync()
    try await devices.sync()
    for (name, rig) in [("mac", mac), ("phone", phone)] {
      let owner = try await rig.store.sessionOwners(["s1"])["s1"]?.task.id
      let namedCard = try await rig.store.card(named.id), stepCard = try await rig.store.card(step.id)
      #expect(owner == named.id, "\(name)：会话归 \(owner == step.id ? "提上来的那一步" : String(describing: owner))；登录页白屏挂着 \(String(describing: namedCard?.piSessionID))、那一步挂着 \(String(describing: stepCard?.piSessionID))")
    }
  }

  /// 审查 review-life 第十一轮发现 1(a)：宿主因为他挂上有名任务把补的那件收进回收站，手机在那件下面加一步（会话的绑定随之交给那一步，
  /// 手机改了那件自己那一行）。`stepAfterCollect` 为 false：手机先加、宿主后收；true：宿主先收、手机还没拉到才加。
  /// 应当：两种先后一样——那件在回收站（不列）、那一步在上层，看板上没有空白任务；会话做他挂上的有名任务，不被请休眠、不多补一件。
  /// 接受（这一轮不修，另开工单）：宿主先收的那一例，手机那一版改得比删晚，按"后写的赢"那件以空白任务连同那一步回到看板。会话那几句照样过。
  @Test(arguments: [false, true])
  func 宿主收空任务时手机正给它加一步_会话照旧做他挂上的那件_那件不以空白任务回来(stepAfterCollect: Bool) async throws {
    let empty = try await devices.sessionWithItsTask("s1", timing: clock)
    var step: Card?
    if !stepAfterCollect { step = try await phone.store.createTask("先复现", under: empty) }
    await nextMillisecond()
    let named = try await mac.store.createTask("登录页白屏")
    try await mac.store.bindSession("s1", to: named.id)
    #expect(try await mac.store.card(empty)?.deletedAt != nil, "前提：宿主收进回收站")
    if stepAfterCollect {
      try await devices.push(mac)
      await nextMillisecond()
      step = try await phone.store.createTask("先复现", under: empty)
    }
    let stepID = try #require(step?.id)
    #expect(try await phone.store.card(stepID)?.piSessionID == "s1", "前提：手机上会话的绑定交给了那一步")
    try await devices.sync()

    for (name, rig) in [("mac", mac), ("phone", phone)] {
      let parent = try await rig.store.card(empty)
      let lifted = try await rig.store.card(stepID)
      withKnownIssue("接受：挂着会话的任务被删之后另一台在它下面加一步，绑定交给那一步改了任务那一行，后写的赢，任务回来") {
        #expect(parent?.deletedAt != nil, "\(name)：那件以空白任务回来了（\(String(describing: parent?.body))，下面挂着那一步）")
        #expect(lifted?.deletedAt == nil && lifted?.parentID == nil, "\(name)：那一步没在上层（parent \(String(describing: lifted?.parentID))）")
      } when: { stepAfterCollect }
      #expect(try await rig.store.sessionOwners(["s1"])["s1"]?.task.id == named.id, "\(name)：s1 做的不是他挂上的登录页白屏")
      let open = try await devices.openTasks(of: "s1", on: rig).map(\.body)
      #expect(open == ["登录页白屏"], "\(name)：挂着 s1 的没做完的：\(open)")
    }
    #expect(try await mac.store.deliveryRequests(toSession: "s1").filter { $0.mode == .known(.end) }.isEmpty, "s1 被请休眠")
  }

  /// 审查 review-life 第十一轮发现 1(b)，同一个根换成他自己删的有名任务：Mac 上他删掉"修登录页"；手机还没拉到，在它下面加了一步。
  /// 应当：挂没挂会话一样，任务留在回收站、那一步提到上层（状态表 21b）。
  /// 接受（这一轮不修，另开工单）：挂着会话的，加一步时会话的绑定交给那一步、手机改了父任务那一行，改得比删晚，后写的赢（状态表 20 的
  /// "绑过会话"），他删掉的任务连同那一步回到看板。
  @Test(arguments: [false, true])
  func 他删掉的任务_另一台随后在它下面加一步_挂没挂会话结果一样(bound: Bool) async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "s1", state: .settled, title: "会话", hosted: true)
    let task = try await mac.store.createTask("修登录页")
    if bound { try await mac.store.bindSession("s1", to: task.id) }
    try await devices.sync()
    await nextMillisecond()
    _ = try await mac.store.trashCard(task.id)
    try await devices.push(mac)
    await nextMillisecond()
    let step = try await phone.store.createTask("先复现", under: task.id)
    try await devices.sync()

    for (name, rig) in [("mac", mac), ("phone", phone)] {
      let parent = try await rig.store.card(task.id)
      let lifted = try await rig.store.card(step.id)
      withKnownIssue("接受：挂着会话的任务被删之后另一台在它下面加一步，绑定交给那一步改了任务那一行，后写的赢，任务回来") {
        #expect(parent?.deletedAt != nil, "\(name)：他删掉的修登录页回来了（挂着会话：\(bound)）")
        #expect(lifted?.deletedAt == nil && lifted?.parentID == nil, "\(name)：那一步没在上层")
      } when: { bound }
    }
  }

  /// 任务挂着会话、步骤都做完了：新版交给最后做完的一步，旧版手机交给第一步。两台谁先修、各修一次，之后都一样，绑定不丢，再同步不来回改。
  /// 新旧两版各修各的，两步会都留着这条会话：各改各的那一行，都做完了，归属按同一个次序只认一步。
  @Test(arguments: [false, true], ["手机先修", "Mac 先修", "各修各的"])
  func 步骤都做完时_新旧两版各把会话交给一步_两台收敛(oldPhone: Bool, order: String) async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "s1", state: .thinking, title: "s1", hosted: true)
    let task = try await mac.store.createTask("发布")
    try await mac.store.setStatus(task.id, .inProgress)
    try await devices.sync()
    try await mac.store.bindSession("s1", to: task.id)
    var steps: [UUID] = []
    for name in ["一", "二", "三"] { steps.append(try await phone.store.createTask(name, under: task.id).id) }
    let first = steps[0], last = steps[1]
    for step in [first, steps[2], last] {
      await nextMillisecond()
      try await phone.store.setStatus(step, .done)
    }
    let untouched = try #require(try await phone.store.card(last)).modifiedAt

    if order != "手机先修" { try await devices.push(phone) }
    if order != "Mac 先修" { try await devices.push(mac) }
    if order != "手机先修" { try await devices.pull(mac) }
    if order == "Mac 先修" { try await devices.push(mac) }
    await nextMillisecond()
    try await devices.pull(phone)
    let handedByOldPhone = oldPhone && order != "Mac 先修"
    if handedByOldPhone {
      try #require(try await phone.store.card(last)?.piSessionID == "s1", "前提：手机自己修了一次")
      let raw = RawDB(phone.fixture.url)
      try raw.exec("""
        UPDATE cards SET (piSessionID, sessionBindingRevision, modifiedAt) =
          (SELECT piSessionID, sessionBindingRevision, modifiedAt FROM cards WHERE id = '\(last.uuidString.lowercased())')
          WHERE id = '\(first.uuidString.lowercased())'
        """)
      try raw.exec("""
        UPDATE cards SET piSessionID = NULL, sessionBindingRevision = NULL, modifiedAt = \(Int64((untouched.timeIntervalSince1970 * 1000).rounded()))
          WHERE id = '\(last.uuidString.lowercased())'
        """)
      // 裸连接的写入不发变更通知：照收到别的进程的通知那样记一笔。否则推不推得出去，要看手机自己上一次写入的通知到得早晚
      await phone.store.syncChanged(nil, in: [.cards], urgent: false)
    }

    func cards() async throws -> [[Card]] {
      var read: [[Card]] = []
      for rig in [mac, phone] {
        var tree: [Card] = []
        for id in [task.id] + steps { tree.append(try #require(try await rig.store.card(id))) }
        read.append(tree)
      }
      return read
    }
    try await devices.sync()
    let settled = try await cards()
    #expect(settled[0] == settled[1], "两台不同")
    let holders = settled[0].filter { $0.piSessionID == "s1" }.map(\.id)
    if handedByOldPhone {
      #expect(!holders.isEmpty && Set(holders).isSubset(of: [first, last]), "绑定丢了，或还留在任务上")
    } else {
      #expect(holders == [last], "绑定没交给最后做完的一步")
    }
    try await devices.sync()
    let again = try await cards()
    #expect(again == settled, "静止之后又改写")
  }
}
