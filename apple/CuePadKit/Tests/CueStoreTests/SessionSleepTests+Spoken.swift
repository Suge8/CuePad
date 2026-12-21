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
}
