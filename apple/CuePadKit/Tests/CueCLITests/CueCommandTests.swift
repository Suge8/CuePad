#if os(macOS)
@testable import CueStore
import Foundation
import Testing

@testable import CueCLI

/// 会话之间经 Cue 传话：从会话里跑的 `cuepad cue` 看到 Cue 的工具，每一停归谁。在等的会话，要么会叫醒 Cue，要么归他。
@Suite struct CueCommandTests {
  private let sandbox: Fixture
  private var store: CueStore { sandbox.store }
  private let recorder: StateRecorder

  init() throws {
    sandbox = try Fixture()
    recorder = StateRecorder(store: sandbox.store, hostID: "mac-a", bootID: TestBoot.id)
  }

  private func enable() async throws {
    try await store.updateCueProfile { ($0.hostID, $0.enabledAt) = ("mac-a", .now) }
    try await store.recordMacPresence(host: "mac-a", bootID: TestBoot.id) { true }
  }

  /// 「修底栏」与「滚动变丝滑」都在做，都是他开的
  private func both() async throws {
    try await enable()
    for (session, title) in [("bar", "修底栏"), ("glide", "滚动变丝滑")] {
      let task = try await store.createTask(title)
      try await runs(session, title: title)
      try await store.linkCard(task.id, toSession: session)
    }
  }

  /// 开一轮：他说的，或 `said` 这句（Cue 说的）开的。Agent 每请求一次模型都可能重记这一轮何时开始
  private func runs(_ session: String, title: String? = nil, by said: DeliveryRequest? = nil) async throws {
    await nextMillisecond()
    if let said { try await store.finishDelivery(said, .succeeded, at: .now) }
    try await recorder.update(
      sessionID: session, state: .thinking, title: title, turnStartedAt: .now, turnOpener: TurnOpener(delivery: said?.id ?? UUID(), cue: said != nil))
  }

  private func stops(_ session: String, saying reply: String) async throws {
    await nextMillisecond()
    try await recorder.update(sessionID: session, state: .thinking, turnStartedAt: .now)
    try await recorder.update(sessionID: session, state: .settled)
    try await store.writeTranscript(SessionTranscript(sessionID: session, messages: [], recap: Recap(lastPrompt: "接着做", lastReply: reply, answeredAt: .now)))
  }

  @discardableResult
  private func cue(_ verb: String, _ text: String, from session: String) async -> CLIResult {
    await sandbox.run("cue", verb, text, environment: [AgentKind.watchedSessionVariable: session])
  }

  private func say(_ text: String, to session: String) async throws -> DeliveryRequest { try await store.speak(text, to: session, host: "mac-a", cue: true) }

  private func shown(_ session: String) async throws -> SessionShown.Status {
    SessionShown(try #require(try await store.sessionState(session)), cue: try await store.cueDuty()).status
  }

  private func awaited(_ session: String) async throws -> String? {
    try await store.handoffs([try #require(try await store.sessionState(session))], store.cueDuty())[session]?.name
  }

  private func wakes() async throws -> [CueChange] { try await store.cueChanges(after: CueMarks(try await store.lastWrite())).changes }

  /// Cue 醒来的一轮：看到这些变化，做 `act`，做完收尾（`CueKeeper`）
  private func round(_ act: ([CueChange]) async throws -> Void = { _ in }) async throws {
    let changes = try await wakes()
    try await act(changes)
    for stop in changes.compactMap(\.stop) { _ = try await store.leaveUnattended(stop) }
    try await store.hear(changes.flatMap(\.heard).map(\.id), his: false)
  }

  @Test func 一条会话等另一条合并_经Cue转_全程不用他传话() async throws {
    try await both()
    let asked = await cue("ask", "等「滚动变丝滑」的分支合进主干，合了告诉我", from: "bar")
    #expect(asked.code == 0 && asked.out.contains("end your turn"), "\(asked)")
    #expect(try await wakes().isEmpty, "它停下了再一起看")
    try await stops("bar", saying: "改好了，等那条先合")
    #expect(try await shown("bar") == .cueAsking, "停下来等的是 Cue")
    #expect(try await store.sessionsAwaitingReply().isEmpty)
    #expect(try await store.reach(.session(SessionState.recordID(sessionID: "bar"), .awaitsReply)) == nil, "不推给他")

    try await MCPTests.Server.run(library: sandbox.directory, arguments: ["mcp", "--wait", "0"]) { server in
      try await round { changes in
        #expect(changes.map(\.kind) == [.asked] && changes.first?.heard.first?.text.contains("合了告诉我") == true)
        #expect(try await server.call("task", ["action": "peek"]).contains("问了你，在等你回话"))
        // 那条在跑他开的一轮，照样说得进去
        try await server.call("task", ["action": "say", "session": "glide", "text": "「修底栏」等你的分支合，合了用 cuepad cue tell 告诉我"])
        #expect(try await server.call("task", ["action": "wait", "session": "bar", "on": "滚动变丝滑"]).contains("「滚动变丝滑」工作中"))
      }
      #expect(try await shown("bar") == .resting)
      #expect(try await awaited("bar") == "滚动变丝滑")
      #expect(try await wakes().isEmpty, "等着的不再叫醒 Cue")

      let told = await cue("tell", "分支合进主干了", from: "glide")
      #expect(told.code == 0 && !told.out.contains("end your turn"), "\(told)")
      try await round { changes in
        #expect(changes.map(\.kind) == [.told])
        let said = try await server.call("task", ["action": "say", "session": "bar", "text": "合了，接着做"])
        #expect(said.contains("你说了这句就不等了"))
      }
      #expect(try await wakes().isEmpty)
    }
    try await stops("glide", saying: "合好了，顺带修了一处闪烁")
    #expect(try await shown("glide") == .awaitsReply, "知会过 Cue 的，做完照旧给他看")
    let relayed: DeliveryRequest = try #require(try await store.deliveryRequests(toSession: "bar").last)
    try await runs("bar", by: relayed)
    try await stops("bar", saying: "做完了")
    #expect(try await shown("bar") == .awaitsReply)
  }

  /// 等的那条停着等他点头时 Cue 就让它等：点了头、做完，那条一个字不说，也叫 Cue 来接上
  @Test func 那边做完忘了说_停下就叫Cue来接上() async throws {
    try await both()
    try await stops("glide", saying: "做好了，合并要你点头")
    await cue("ask", "等「滚动变丝滑」合进主干", from: "bar")
    try await stops("bar", saying: "改好了，等那条先合")
    #expect(try await wakes().map(\.kind) == [.asked], "没给去处就一直欠着")
    try await round { _ in
      let (awaited, _) = try await store.wait("bar", on: "glide")
      #expect(awaited.lastReply == "做好了，合并要你点头")
    }
    #expect(try await wakes().isEmpty)

    try await runs("glide")
    #expect(try await wakes().isEmpty)
    try await stops("glide", saying: "合进主干了")
    // Cue 看过了还是没管：留给他，不会悄悄等下去
    try await round { changes in
      #expect(changes.map(\.session?.sessionID) == ["bar"])
      let his = try await store.sessionsAwaitingReply().map(\.sessionID), glide = try await store.sessionState("glide")
      #expect(his == ["glide"] && glide?.lastReply == "合进主干了" && changes.first?.arrival == glide.map(CueArrival.stopped))
    }
    #expect(try await shown("bar") == .awaitsReply)
    #expect(try await wakes().isEmpty)
  }

  /// Cue 那一轮还没做完，等的那条就停了：它没看过这个结果，不能当它看过。`leaving`：Cue 让它等着，又把这一停留给他，那条就停在两步之间
  @Test(arguments: [false, true])
  func 等的那条赶在Cue收尾前停下_照样再叫醒它(leaving: Bool) async throws {
    try await both()
    await cue("ask", "等「滚动变丝滑」合进主干", from: "bar")
    try await stops("bar", saying: "改好了，等那条先合")
    try await round { _ in
      _ = try await store.wait("bar", on: "glide")
      try await stops("glide", saying: "合进主干了")
      if leaving { try await store.leaveToYou("bar") }
    }
    #expect(Set(try await store.sessionsAwaitingReply().map(\.sessionID)) == (leaving ? ["bar", "glide"] : ["glide"]))
    #expect(try await wakes().map(\.session?.sessionID) == ["bar"])
    try await round { _ in try await store.leaveToYou("bar") }
    #expect(try await wakes().isEmpty, "看过了、留给他了，不再叫")
  }

  /// 真模型常先应它一声「先歇着，合了告诉你」再让它等；他半路也会去问它一句
  @Test func 等着的时候又说了话_还在等_他问的那句答完归他看() async throws {
    try await both()
    await cue("ask", "等「滚动变丝滑」合进主干", from: "bar")
    try await stops("bar", saying: "改好了，等那条先合")
    try await round { _ in
      let said = try await say("先歇着，合了告诉你", to: "bar")
      _ = try await store.wait("bar", on: "glide")
      try await runs("bar", by: said)
      try await stops("bar", saying: "好，等着")
    }
    #expect(try await store.sessionsAwaitingReply().isEmpty)
    #expect(try await awaited("bar") == "滚动变丝滑")

    try await runs("bar")
    try await stops("bar", saying: "还差合并这一步")
    #expect(try await shown("bar") == .awaitsReply, "他问的，答了归他看")
    #expect(try await wakes().isEmpty)
    try await stops("glide", saying: "合进主干了")
    #expect(try await wakes().map(\.session?.sessionID) == ["bar"], "等的那条好了照样接上")
  }

  /// 命令行答应了「Cue has it」：停下之前别人又对它说了什么，问的话都到得了 Cue
  @Test(arguments: [true, false])
  func 问完还没停又有人对它说话_问的照样告诉Cue(his: Bool) async throws {
    try await both()
    await cue("ask", "谁在改底栏的位置？", from: "bar")
    if his { try await runs("bar") } else { try await store.finishDelivery(say("顺带把间距也量一下", to: "bar"), .succeeded, at: .now) }
    try await stops("bar", saying: "量好了，位置的事等回话")
    let status = try await shown("bar")
    #expect(status == (his ? .awaitsReply : .cueAsking))
    try await round { changes in
      let change = try #require(changes.first)
      #expect(change.kind == .asked && change.heard.map(\.text) == ["谁在改底栏的位置？"] && (change.stop == nil) == his)
    }
    #expect(try await shown("bar") == .awaitsReply)
    #expect(try await wakes().isEmpty, "说过一次就够")
  }

  /// 他来说话的那一轮信封里也有会话问的；没顾上的下一轮再叫，答了的不再叫。问完他又对它说过话、这一停归他的（`his`）也一样
  @Test(arguments: [true, false], [true, false])
  func 他来说话的那一轮(answered: Bool, his: Bool) async throws {
    try await both()
    await cue("ask", "谁在改底栏的位置？", from: "bar")
    if his { try await runs("bar") }
    try await stops("bar", saying: "位置的事等回话")
    let changes = try await wakes()
    if answered { _ = try await say("没人在改", to: "bar") }
    try await store.hear(changes.flatMap(\.heard).map(\.id), his: true)
    let left = try await wakes().map(\.kind)
    #expect(left == (answered ? [] : [.asked]))
  }

  /// 「这一停给他看」与「在等哪条」各记各的：哪样先来、是不是 CuePad 替 Cue 留的，回复都还在等他，那条一停也照样叫 Cue 接上
  @Test(arguments: ["他刚问过它", "先等再留", "先留再等", "等着时又问、没人管"])
  func 给他看和在等那条互不耽误(_ how: String) async throws {
    try await both()
    await cue("ask", "等「滚动变丝滑」合进主干", from: "bar")
    if how == "他刚问过它" { try await runs("bar") }
    try await stops("bar", saying: "图标两版等你挑；底栏等那条先合")
    try await round { _ in
      if how == "先留再等" { try await store.leaveToYou("bar") }
      let said = how == "等着时又问、没人管" ? try await say("先歇着，合了告诉你", to: "bar") : nil
      _ = try await store.wait("bar", on: "glide")
      if how == "先等再留" { try await store.leaveToYou("bar") }
      if let said { try await runs("bar", by: said) }
    }
    if how == "等着时又问、没人管" {
      await cue("ask", "图标用哪一版？", from: "bar")
      try await stops("bar", saying: "图标等回话")
      try await round()
    }
    #expect(try await shown("bar") == .awaitsReply)
    #expect(try await wakes().isEmpty)
    if how == "先等再留" {
      #expect(try await store.takeBack("bar"))
      #expect(try await awaited("bar") == "滚动变丝滑", "不用他回了，还在等那条")
    }
    try await stops("glide", saying: "合进主干了")
    #expect(try await wakes().map(\.session?.sessionID) == ["bar"])
  }

  @Test func Cue起不来时归他_停用又启用后接着等它() async throws {
    try await both()
    try await store.setCueState(.error)
    let asked = await cue("ask", "谁在改底栏的位置？", from: "bar")
    #expect(asked.code == 0 && asked.out.contains("say so to the user"), "\(asked)")
    try await stops("bar", saying: "问了 Cue，它这会儿起不来")
    #expect(try await shown("bar") == .awaitsReply)
    try await store.setCueState(.settled)
    #expect(try await shown("bar") == .cueAsking, "它起来了就接着等它")
    await nextMillisecond()
    try await enable()
    #expect(try await wakes().map(\.kind) == [.asked])
    try await round { _ in _ = try await store.wait("bar", on: "glide") }
    await nextMillisecond()
    try await enable()
    try await stops("glide", saying: "合进主干了")
    #expect(try await wakes().map(\.session?.sessionID) == ["bar"])
  }

  @Test func 等不到的不让等() async throws {
    try await both()
    for session in ["bar", "glide"] { try await stops(session, saying: "等对方") }
    _ = try await store.wait("bar", on: "glide")
    await #expect(throws: CueStoreError.cannotWait("滚动变丝滑", .circular)) { _ = try await store.wait("glide", on: "bar") }
    await #expect(throws: CueStoreError.cannotWait("修底栏", .circular)) { _ = try await store.wait("bar", on: "bar") }
    try await recorder.end(sessionID: "glide")
    #expect(try await wakes().map(\.session?.sessionID) == ["bar"], "它不会再停下了")
    await #expect(throws: CueStoreError.cannotWait("修底栏", .over)) { _ = try await store.wait("bar", on: "glide") }
  }

  @Test func Cue没启用就说明白_让会话自己告诉他() async throws {
    try await runs("bar", title: "修底栏")
    let refused = await cue("ask", "等那条合并", from: "bar")
    #expect(refused.code == 1 && refused.err.contains("Cue is off") && refused.err.contains("Tell the user"), "\(refused)")
    #expect(try await store.cueMessages().isEmpty)
  }
}
#endif
