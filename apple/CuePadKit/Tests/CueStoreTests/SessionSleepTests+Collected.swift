import CueStore
import CueTestSupport
import Foundation
import Testing

/// 不是他删的空任务（宿主收被盖住、多出来的，撤回、划掉时删没用上的）：删的那一刻记下（`Mark.collected`），回收站不列、"清空"不清、
/// 七天后由宿主清，不随之后会话归谁变。他自己删的照列（会话自己那件没写字的也是）。
extension SessionSleepTests {
  /// 审查 review-life 第九轮发现 2(a)：宿主补的空任务（推出去过）被挂上来的有名任务盖住、收进回收站。原来之后有名的那件删掉、归档或交给别的会话，
  /// 会话不再归哪件任务，收掉的那件改按"会话自己那件没写字的任务"列进回收站（名字用会话标题），"清空"会清它，也不再到期清。他没删过的不出现。
  @Test(arguments: ["删", "归档", "交走"]) func 补的空任务被有名任务盖住收走_有名的离开之后_回收站不冒出他没删过的那件(how: String) async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    try await recorder.update(sessionID: "x", state: .settled, title: "整理发布脚本", hosted: true)
    let filled = try #require(try await store.sessionOwners(["x"])["x"]?.task, "前提：宿主补了一件")
    let raw = try RawDB(fixture.url)
    let stored = try raw.rows("SELECT id FROM cards WHERE piSessionID = 'x'")
    try #require(stored.count == 1)
    try raw.exec("INSERT INTO syncRecords (recordName, recordType) VALUES ('\(stored[0][0])', 'Card')")
    let named = try await store.createTask("修登录")
    try await store.bindSession("x", to: named.id)
    #expect(try await store.card(filled.id)?.deletedAt != nil, "前提：补的那件被盖住、收进回收站")
    #expect(try await !store.trashedCards().contains { $0.id == filled.id }, "前提：回收站不列")

    switch how {
    case "删": _ = try await store.trashCard(named.id)
    case "归档": _ = try await store.archive(named.id)
    default:
      try await recorder.update(sessionID: "y", state: .settled, title: "y", hosted: true)
      try await store.bindSession("y", to: named.id)
    }
    let listed = try await store.trashedCards()
    #expect(!listed.contains { $0.id == filled.id }, "他只\(how)了修登录，回收站里多出宿主收掉的那件：\(listed.map { $0.body.isEmpty ? "（空，名字用会话标题）" : $0.body })")
  }

  /// 审查 review-life 第九轮发现 2(b)：对一条没有任务的已结束会话说一句（同一次写入建一件空任务，推出去过），没送到，他划掉：那件没用上、一起删。
  /// 原来会话不归哪件任务，删掉的那件按"会话自己那件没写字的任务"列进回收站（名字用会话标题）、不到期清。他只划掉了一句话，回收站不多出一件。
  @Test func 划掉对已结束会话说的那句_回收站不多出一件() async throws {
    let recorder = try await store.runtimeRecorder(on: "mac")
    try await recorder.update(sessionID: "s1", state: .ended, title: "旧会话")
    let said = try await store.requestDelivery("接着做", to: target("s1"), on: "mac")
    let task = try #require(said.cardID, "前提：说话时建了一件")
    let raw = try RawDB(fixture.url)
    let stored = try raw.rows("SELECT id FROM cards WHERE piSessionID = 's1'")
    try #require(stored.count == 1)
    try raw.exec("INSERT INTO syncRecords (recordName, recordType) VALUES ('\(stored[0][0])', 'Card')")
    #expect(try await store.withdrawDelivery(said.id))
    #expect(try await store.card(task)?.deletedAt != nil, "前提：没用上，一起删")
    let listed = try await store.trashedCards()
    #expect(!listed.contains { $0.id == task }, "划掉一句话，回收站多出一件（名字用会话标题）")
  }

  /// 审查 review-life 第十轮发现 2：宿主收掉的空任务七天后清除，原来走"他永久删除了"那一条（`endPurgedSessions`）：会话那一刻的事刚交给别的会话、
  /// 它还在跑这一轮（规则 7：等这一轮停下），被当场点名结束。别的 Mac 的清理同步来、旧版手机清空回收站也走到这里。不是他删的，不打断这一轮。
  @Test func 宿主收掉的空任务七天后清除_那时会话的事刚交走_它在干活_这一轮不被当场结束() async throws {
    let clock = ManualTiming()
    let store = try Fixture(timing: clock.timing).store
    let recorder = try await store.runtimeRecorder(on: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "x", state: .settled, title: "x", hosted: true)
    let filled = try #require(try await store.sessionOwners(["x"])["x"]?.task.id, "前提：宿主补了一件")
    let named = try await store.createTask("修登录")
    try await store.bindSession("x", to: named.id)
    #expect(try await store.card(filled)?.deletedAt != nil, "前提：补的那件被盖住、收进回收站")

    clock.advance(.seconds(CueStore.collectedEmptyLifetime + 60))
    try await recorder.update(sessionID: "x", state: .thinking)
    try await recorder.update(sessionID: "y", state: .settled, title: "y", hosted: true)
    try await store.bindSession("y", to: named.id)
    let ending = { try await store.deliveryRequests(toSession: "x").filter { $0.mode == .known(.end) }.map(\.content) }
    #expect(try await ending().isEmpty, "前提：x 在干活，等这一轮停下")

    try await store.purgeCollectedEmptyTasks()
    #expect(try await store.card(filled) == nil, "前提：到期清掉了")
    #expect(try await ending().isEmpty, "宿主自己收的那件到期清除，x 正在跑的这一轮被当场点名结束")
  }
}
