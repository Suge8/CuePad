import CueStore
import Foundation
import Testing

/// 事离开会话（交走、删掉、归档）之后，他又不带卡对原会话说话：它自成一件事，同被解绑（`latestDeparture`）；说话的那台同一次写入建那件空任务
/// （`taskForWaking`）。之后没再说过话的（那一轮是离开之前开的，或是 Cue 开的）照旧：这一轮停下就休眠。话写在删除之前、之后才送到的，
/// 由 SessionSleepTests+Deliveries"有话在路上时任务收尾"与 SessionFillSyncTests"删掉任务时有话在路上"守着。
extension SessionSleepTests {
  private var asking: Question { Question(promptID: "p-1", kind: .confirm, text: "要运行 npm test，允许吗？") }

  /// 审查 review-life 第七轮发现 1：原来它一停下来问他就被结束，他回一句"可以"，又重来一遍，要他批准的操作永远做不成。
  @Test(arguments: [false, true])
  func 交走之后对原会话说话_他说的让它自成一件事_停下来问他不休眠_Cue说的照旧休眠(cue: Bool) async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("修登录")
    for id in ["x", "y"] { try await recorder.update(sessionID: id, state: .settled, title: id, hosted: true) }
    try await store.bindSession("x", to: task.id)
    try await store.bindSession("y", to: task.id)
    let executor = executor(ending: recorder)
    try await executor.start()
    _ = try await eventually(store, { try $0.sessionState("x")?.state }) { $0 == .known(.ended) }
    await nextMillisecond()

    let said = try await store.requestDelivery("顺便看下注册页", to: target("x"), on: "mac", cue: cue)
    let own = try await store.sessionOwners(["x"])["x"]?.task
    #expect(cue ? own == nil : own?.body.isEmpty == true && said.cardID == own?.id, "他说的：同一次写入建一件；Cue 说的不建")
    _ = try await eventually(store, { try $0.deliveryRequest(said.id)?.status }) { $0 == .known(.succeeded) }
    try await recorder.update(sessionID: "x", state: .thinking, turnStartedAt: .now, turnOpener: TurnOpener(delivery: said.id, cue: cue))
    try await recorder.update(sessionID: "x", state: .waitingForUser, question: asking)
    if cue {
      try await eventually("Cue 开的这一轮停下：照旧休眠") { try await store.sessionState("x")?.state == .known(.ended) }
    } else {
      #expect(try await ends("x").count == 1, "只有交走时那一次：问他时不休眠")
      #expect(try await store.cueTally().held.contains(try #require(own?.id)), "那件进等你")
      let answer = try await store.requestDelivery("可以，跑吧", to: target("x"), on: "mac")
      _ = try await eventually(store, { try $0.deliveryRequest(answer.id)?.status }) { $0 == .known(.succeeded) }
      try await recorder.update(sessionID: "x", state: .thinking)
      try await recorder.update(sessionID: "x", state: .settled)
      #expect(try await ends("x").count == 1, "答完：它手上有自己的那件，不休眠")
      #expect(try await store.sessionOwners(["x"])["x"]?.task.id == own?.id)
    }
    await executor.stop()
  }

  /// 交走之后别的会话问原会话一句（`cuepad ask`，来源是发问的那条会话）：不算他说过话，不写记号、不建任务；它答完照旧随任务休眠。
  /// 写成"不是 Cue 的话就记他说过"，问一句就让它自成一件事：同次建一件空任务，答完也不休眠。
  @Test func 交走之后同伴问原会话_不算他说过话_不建任务_答完照旧休眠() async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("修登录")
    for id in ["x", "y"] { try await recorder.update(sessionID: id, state: .settled, title: id, hosted: true) }
    try await store.bindSession("x", to: task.id)
    try await store.bindSession("y", to: task.id)
    await nextMillisecond()

    let asked = try await store.seedAsked("日志放哪了？", to: "x", on: "mac", from: "y")
    #expect(try await store.sessionOwners(["x"])["x"] == nil, "同伴问一句就给它建了一件")
    #expect(try await store.deliveryRequest(asked)?.cardID == nil)
    try await recorder.update(sessionID: "x", state: .thinking, turnStartedAt: .now, turnOpener: TurnOpener(delivery: asked, cue: false))
    try await recorder.update(sessionID: "x", state: .settled)
    #expect(try await store.sessionState("x")?.askedBy == "y")
    #expect(try await store.sessionOwners(["x"])["x"] == nil, "答完它有了自己的一件")
    let executor = executor(ending: recorder)
    try await executor.start()
    _ = try await eventually(store, { try $0.sessionState("x")?.state }) { $0 == .known(.ended) }
    await executor.stop()
  }

  /// 删掉、归档同交走：之后他又对它说话，它自成一件事，看板上有它的那件，答完不休眠；那件删掉的、归档的不重开。
  @Test(arguments: ["trash", "archive"])
  func 事删掉或归档之后他又对原会话说话_自成一件事_答完不休眠(how: String) async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("修登录")
    try await recorder.update(sessionID: "x", state: .settled, title: "x", hosted: true)
    try await store.bindSession("x", to: task.id)
    if how == "trash" { try await store.trashCard(task.id) } else { _ = try await store.archive(task.id) }
    #expect(try await ends("x").count == 1, "闲着：随之休眠")
    await nextMillisecond()

    _ = try await store.requestDelivery("还有个问题", to: target("x"), on: "mac")
    let own = try #require(try await store.sessionOwners(["x"])["x"]?.task)
    #expect(own.id != task.id && own.body.isEmpty, "建一件，不重开删掉、归档的那件")
    #expect(try await ends("x").filter(\.isOpen).isEmpty, "随任务休眠作罢")
    try await recorder.update(sessionID: "x", state: .thinking)
    try await recorder.update(sessionID: "x", state: .settled)
    #expect(try await ends("x").filter(\.isOpen).isEmpty, "答完：手上有自己的那件，不休眠")
  }

  /// 审查 review-life 第九轮（复核）：第七轮发现 1 的原走法，交走后他对原会话说两句，每次它停下来问他。原来被结束 3 次；现在只在交走时那一次。
  @Test func 交走后他对原会话说两句_每次停下来问他_只在交走时结束一次() async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("修登录")
    for id in ["x", "y"] { try await recorder.update(sessionID: id, state: .settled, title: id, hosted: true) }
    try await store.bindSession("x", to: task.id)
    try await store.bindSession("y", to: task.id)
    let executor = executor(ending: recorder)
    try await executor.start()
    _ = try await eventually(store, { try $0.sessionState("x")?.state }) { $0 == .known(.ended) }
    for round in 1...2 {
      await nextMillisecond()
      let said = try await store.requestDelivery(round == 1 ? "顺便看下注册页" : "可以，跑吧", to: target("x"), on: "mac")
      _ = try await eventually(store, { try $0.deliveryRequest(said.id)?.status }) { $0 == .known(.succeeded) }
      try await recorder.update(sessionID: "x", state: .thinking, turnStartedAt: .now, turnOpener: TurnOpener(delivery: said.id, cue: false))
      try await recorder.update(
        sessionID: "x", state: .waitingForUser, question: Question(promptID: "p-\(round)", kind: .confirm, text: "要运行 npm test，允许吗？"))
      await quietPeriod(.milliseconds(300))
      #expect(try await store.sessionState("x")?.state == .known(.waitingForUser), "第 \(round) 次他说话后停下来问他：被结束了")
    }
    #expect(try await ends("x").count == 1, "只有交走时那一次")
    await executor.stop()
  }

  /// 审查 review-life 第九轮发现 1：事交走时会话在干活（规则 7：等这一轮停下）。他对它说一句（同一次写入建了一件空任务），没交出去就撤回：
  /// 那件没用上、一起删。原来删的是一件从没上传过的空任务（这台是宿主、还没推出去），直接清除，被当成他永久删除，宿主当场点名结束会话、
  /// 停下正在跑的一轮；清除也不留它离开会话的记录，停下来问他时又自成一件事。现在挂着会话的空任务一律走回收站。
  @Test func 交走时会话在干活_他说一句又撤回_这一轮不被当场结束() async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("修登录")
    for id in ["x", "y"] { try await recorder.update(sessionID: id, state: .settled, title: id, hosted: true) }
    try await store.bindSession("x", to: task.id)
    try await recorder.update(sessionID: "x", state: .thinking)
    try await store.bindSession("y", to: task.id)
    #expect(try await ends("x").isEmpty, "前提：x 在干活，等这一轮停下")
    await nextMillisecond()
    let said = try await store.requestDelivery("顺便看下注册页", to: target("x"), on: "mac")
    let own = try #require(try await store.sessionOwners(["x"])["x"]?.task, "前提：他说的这句建了一件")
    #expect(said.cardID == own.id && own.body.isEmpty)
    #expect(try await store.withdrawDelivery(said.id))
    #expect(try await store.sessionOwners(["x"])["x"] == nil, "前提：那件没用上，一起删了")
    let ending = try await ends("x")
    #expect(ending.isEmpty, "撤回一句话，x 正在跑的这一轮被当场点名结束：\(ending.map(\.content))")

    try await recorder.update(sessionID: "x", state: .waitingForUser, question: asking)
    #expect(try await store.sessionOwners(["x"])["x"] == nil, "撤回的话他没说成：x 不该自成一件事、补一件")
    #expect(try await ends("x").filter(\.isOpen).count == 1, "停下来问他：照规则 7 随任务休眠")
  }

  /// 审查 review-life 第九轮（复核）：同上，那件已经推出去过（回收站里留着，不算永久删除）。撤回之后"他说过话"的记号仍在，但删掉的那件
  /// 离开得更晚：撤回的话他没说成，按规则 7 照旧，这一轮停下就随任务休眠。
  @Test func 交走时会话在干活_他说一句又撤回_停下来问他照旧随任务休眠() async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    let task = try await store.createTask("修登录")
    for id in ["x", "y"] { try await recorder.update(sessionID: id, state: .settled, title: id, hosted: true) }
    try await store.bindSession("x", to: task.id)
    try await recorder.update(sessionID: "x", state: .thinking)
    try await store.bindSession("y", to: task.id)
    await nextMillisecond()
    let said = try await store.requestDelivery("顺便看下注册页", to: target("x"), on: "mac")
    let own = try #require(try await store.sessionOwners(["x"])["x"]?.task)
    let raw = try RawDB(fixture.url)
    let stored = try raw.rows("SELECT id FROM cards WHERE piSessionID = 'x' AND body = '' AND completedAt IS NULL AND deletedAt IS NULL")
    try #require(stored.count == 1)
    try raw.exec("INSERT INTO syncRecords (recordName, recordType) VALUES ('\(stored[0][0])', 'Card')")
    #expect(try await store.withdrawDelivery(said.id))
    #expect(try await store.card(own.id)?.deletedAt != nil, "前提：那件进了回收站")
    #expect(try await ends("x").isEmpty, "前提：没有当场点名结束")

    try await recorder.update(sessionID: "x", state: .waitingForUser, question: asking)
    let owner = try await store.sessionOwners(["x"])["x"]
    #expect(owner == nil, "撤回的话让 x 自成一件事、补了一件：\(String(describing: owner?.task.id))")
    #expect(try await ends("x").filter(\.isOpen).count == 1, "停下来问他：照规则 7 随任务休眠")
  }

  /// 第十轮接受的那一条（审查 review-life 第十轮补的用例），按已知问题钉住：事交走后，他对还在干活的原会话发一条不开新一轮的斜杠命令
  /// （/compact），它就自成一件事：发的那台建一件空任务，这一轮停下不休眠。应当：不开新一轮的斜杠命令不算他说过话。哪天改了口径，它会报"已知问题没出现"。
  @Test func 接受_事交走后对原会话发不开新一轮的斜杠命令_它自成一件事() async throws {
    let clock = ManualTiming()
    let store = try Fixture(timing: clock.timing).store
    let recorder = try await store.runtimeRecorder(on: "mac", timing: clock.timing)
    let task = try await store.createTask("修登录")
    for id in ["x", "y"] { try await recorder.update(sessionID: id, state: .settled, title: id, hosted: true) }
    try await store.bindSession("x", to: task.id)
    try await recorder.update(sessionID: "x", state: .thinking)
    try await store.bindSession("y", to: task.id)
    clock.advance(.milliseconds(5))
    let compact = try await store.requestDelivery("/compact", to: SendTarget(kind: .piSession, name: "x", ref: "x"), on: "mac", mode: .command)
    let built = compact.cardID
    withKnownIssue("接受：不开新一轮的斜杠命令也算他说过话，让事已离开的会话自成一件事") {
      #expect(built == nil, "发 /compact 建了一件空任务")
    }
  }
}
