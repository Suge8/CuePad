import CueStore
import CueTestSupport
import Foundation
import Testing

/// 随机走查（审查 review-life 第九轮起，第十轮加了撤回、清空、全推上去）：把"自成一件事"、"事离开之后他又说话"、自动删的空任务放在一起走。
/// 会话 x 由一件任务开工开出来（有的在它登记之前就把任务拖回待办、或加了一步），之后按随机先后挂有名任务、做完、拖回待办、加一步再删掉那一步、交给别的会话、删、归档、解绑、他说话、Cue 说话、自己开工、问他、歇下、给空任务起名、
/// 他说一句没送到再划掉（撤回连带删那件；x 干活时也做）、清空回收站、全推上去过（没上传过与上传过两支都走）；每步之后等宿主归位、执行器办完投送，查：
/// 1. 挂着 x 的、没做完的顶层任务，看板上至多一件；
/// 2. 挂着 x、没做完、没删的空任务都在看板上（被盖住的宿主当场收，不留读取处藏着、宿主不收的）；
/// 3. x 活着、停着、没有话在路上：手上有一件没做完的事（否则该已休眠，不卡在"活着、没事、也不休眠"）；
/// 4. 他刚对 x 说过话、x 接着停下来问他：x 不被结束（不论之前事怎么离开它）；
/// 5. 回收站只列他删过的（宿主收的、划掉连带删的不列）；
/// 6. 除了他清空回收站那一步，x 不被点名结束（自动删的不当永久删除）。
/// 重放或加量：`TEST_RUNNER_REVIEW_WALK_SEEDS=17` 或 `=1-400`，`TEST_RUNNER_REVIEW_WALK_STEPS=14`。
@MainActor
@Suite struct SessionWalkTests {
  static let environment = ProcessInfo.processInfo.environment
  static let seeds: [UInt64] = {
    let bounds = (environment["REVIEW_WALK_SEEDS"] ?? "1-150").split(separator: "-").compactMap { UInt64($0) }
    return bounds.count == 2 ? Array(bounds[0]...bounds[1]) : bounds
  }()
  static let steps = environment["REVIEW_WALK_STEPS"].flatMap { Int($0) } ?? 10

  /// 这批种子分几段、一段一条用例，各在自己的时限之内：整批放一条，几个检出一起跑测试时要 128–202 秒，越过 120 秒的时限。
  nonisolated static let parts: UInt64 = 5

  @Test(arguments: 0..<parts)
  func 随机先后_事来来去去_宿主与看板不打架(part: UInt64) async throws {
    var broken: [String] = []
    for seed in Self.seeds where seed % Self.parts == part {
      let walk = try await Walk(seed: seed)
      if let issue = try await walk.play(steps: Self.steps) { broken.append("种子 \(seed)：\(issue)\n  " + walk.trace.joined(separator: "\n  ")) }
      if Self.environment["REVIEW_WALK_SHOW"] != nil { print("WALK 种子 \(seed)\n  " + walk.trace.joined(separator: "\n  ")) }
      await walk.stop()
      if broken.count >= 4 { break }
    }
    #expect(broken.isEmpty, "\(broken.joined(separator: "\n\n"))")
  }
}

@MainActor
private final class Walk {
  enum Op: CaseIterable { case bindNamed, complete, handAway, trash, archive, unbind, backToTodo, stepAndTrash, hisSpeak, cueSpeak, work, ask, settle, nameIt, strike, emptyTrash, upload }

  let fixture: Fixture
  var store: CueStore { fixture.store }
  let recorder: StateRecorder
  let executor: DeliveryExecutor
  var rng: UInt64
  var trace: [String] = []
  var made = 0
  var userDeleted: Set<UUID> = []
  let x = SendTarget(kind: .piSession, name: "x", ref: "x")

  init(seed: UInt64) async throws {
    rng = seed
    fixture = try Fixture()
    let store = fixture.store
    let recorder = try await store.runtimeRecorder(on: "mac")
    self.recorder = recorder
    executor = DeliveryExecutor(store: store, hostID: "mac", onIssue: { _ in }) { request, _ in
      if request.mode == .known(.end), let ref = request.target.ref { try? await recorder.end(sessionID: ref, confirming: request.coveredEndRequests) }
      return request.content.hasPrefix("没送到") ? .failed(ShownText("Pi 已经退出")) : .succeeded
    }
    try await executor.start()
    let task = try await store.createTask("开工的")
    let launch = try await store.requestLaunch(LaunchRequest(project: Project.defaultID, prompt: nil, token: "t"), title: "x", on: "mac", card: task.id)
    switch roll(3) {
    case 0:
      try await store.setStatus(task.id, .todo)
      trace.append("x 登记之前，开工的拖回待办")
    case 1:
      _ = try await store.createTask("先加的一步", under: task.id)
      trace.append("x 登记之前，给开工的加一步")
    default: break
    }
    _ = try await eventually(store, { try $0.deliveryRequest(launch.id)?.status }) { $0 == .known(.succeeded) }
    try await recorder.update(sessionID: "x", state: .settled, title: "x", launchToken: "t", hosted: true)
  }

  func stop() async { await executor.stop() }

  private func roll(_ n: Int) -> Int {
    rng &+= 0x9E37_79B9_7F4A_7C15
    var z = rng
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return Int((z ^ (z >> 31)) % UInt64(n))
  }

  private var state: WorkState? { get async throws { try await store.sessionState("x")?.state.known } }

  private func owner() async throws -> Card? { try await store.sessionOwners(["x"])["x"]?.task }

  func play(steps: Int) async throws -> String? {
    if let issue = try await settleAndCheck(afterHisAsk: false) { return issue }
    for _ in 0..<steps {
      await nextMillisecond()
      let weighted = Op.allCases + [.hisSpeak, .hisSpeak, .cueSpeak, .bindNamed, .strike, .strike, .work]
      let op = weighted[roll(weighted.count)]
      let explicitBefore = try await explicitEnds()
      let spoke = try await apply(op)
      if let issue = try await settleAndCheck(afterHisAsk: spoke) { return issue }
      if op != .emptyTrash, try await explicitEnds() > explicitBefore { return "他没清除什么，x 被点名结束（\(op)）" }
      let listed = try await store.trashedCards().map(\.id).filter { !userDeleted.contains($0) }
      if !listed.isEmpty { return "回收站列出他没删过的：\(listed)" }
    }
    return nil
  }

  /// 做一步；交回"他刚说了话、x 接着停下来问他"。
  private func apply(_ op: Op) async throws -> Bool {
    let live = try await state.map { $0 != .ended } ?? false
    let owned = try await owner()
    made += 1
    do {
      switch op {
      case .bindNamed:
        let task = try await store.createTask("有名 \(made)")
        try await store.bindSession("x", to: task.id)
        trace.append("挂上有名 \(made)")
      case .complete:
        guard let owned, owned.completedAt == nil else { return false }
        try await store.setStatus(owned.id, .done)
        trace.append("做完 \(owned.body.isEmpty ? "空的那件" : owned.body)")
      case .handAway:
        guard let owned else { return false }
        let helper = "y\(made)"
        try await recorder.update(sessionID: helper, state: .settled, title: helper, hosted: true)
        try await store.bindSession(helper, to: owned.id)
        trace.append("把 \(owned.body.isEmpty ? "空的那件" : owned.body) 交给 \(helper)")
      case .trash:
        guard let owned else { return false }
        _ = try await store.trashCard(owned.id)
        userDeleted.insert(owned.id)
        trace.append("删 \(owned.body.isEmpty ? "空的那件" : owned.body)")
      case .archive:
        guard let owned else { return false }
        _ = try await store.archive(owned.id)
        trace.append("归档 \(owned.body.isEmpty ? "空的那件" : owned.body)")
      case .unbind:
        guard let owned else { return false }
        try await store.unbindSession(from: owned.id)
        trace.append("解绑 \(owned.body.isEmpty ? "空的那件" : owned.body)")
      case .backToTodo:
        guard let owned, owned.completedAt == nil else { return false }
        try await store.setStatus(owned.id, .todo)
        trace.append("拖回待办 \(owned.body.isEmpty ? "空的那件" : owned.body)")
      case .stepAndTrash:
        guard let owned, owned.completedAt == nil else { return false }
        let step = try await store.createTask("一步 \(made)", under: owned.id)
        _ = try await store.trashCard(step.id)
        userDeleted.insert(step.id)
        trace.append("给 \(owned.body.isEmpty ? "空的那件" : owned.body) 加一步，再删掉那一步")
      case .hisSpeak, .cueSpeak:
        guard try await state != .thinking else { return false }
        let cue = op == .cueSpeak
        let said = try await store.requestDelivery("话 \(made)", to: x, on: "mac", cue: cue)
        _ = try await eventually(store, { try $0.deliveryRequest(said.id)?.status }) { $0 == .known(.succeeded) }
        try await recorder.update(sessionID: "x", state: .thinking, turnStartedAt: .now, turnOpener: TurnOpener(delivery: said.id, cue: cue))
        let asks = roll(2) == 0
        if asks {
          try await recorder.update(sessionID: "x", state: .waitingForUser, question: Question(promptID: "p\(made)", kind: .confirm, text: "允许吗？"))
        } else {
          try await recorder.update(sessionID: "x", state: .settled)
        }
        trace.append("\(cue ? "Cue" : "他")说话，x 跑完\(asks ? "停下来问他" : "歇下")")
        return !cue && asks
      case .work:
        guard live, try await state != .thinking else { return false }
        try await recorder.update(sessionID: "x", state: .thinking)
        trace.append("x 自己开工")
      case .ask:
        guard live else { return false }
        try await recorder.update(sessionID: "x", state: .waitingForUser, question: Question(promptID: "q\(made)", kind: .confirm, text: "先修哪个？"))
        trace.append("x 停下来问他")
      case .settle:
        guard live else { return false }
        try await recorder.update(sessionID: "x", state: .settled)
        trace.append("x 歇下")
      case .strike:
        guard try await state != nil else { return false }
        let said = try await store.requestDelivery("没送到 \(made)", to: x, on: "mac")
        _ = try await eventually(store, { try $0.deliveryRequest(said.id)?.status }) { $0 == .known(.failed) }
        let struck = try await store.withdrawFailedDelivery(said.id)
        trace.append("他说一句（\(said.cardID == nil ? "没建" : "建了一件")），没送到，划掉\(struck ? "" : "（没划掉）")")
      case .emptyTrash:
        try await store.emptyTrash()
        userDeleted = []
        trace.append("他清空回收站")
      case .upload:
        try RawDB(fixture.url).exec("INSERT OR IGNORE INTO syncRecords (recordName, recordType) SELECT id, 'Card' FROM cards")
        trace.append("全推上去过")
      case .nameIt:
        guard let owned, owned.completedAt == nil, owned.body.isEmpty else { return false }
        let name = "起名 \(made)"
        try await store.updateCard(owned.id) { $0.body = name }
        trace.append("给空的那件起名 起名 \(made)")
      }
    } catch {
      trace.append("\(op) 被拒：\(error)")
    }
    return false
  }

  private func explicitEnds() async throws -> Int {
    try await store.deliveryRequests(toSession: "x").filter { $0.end == .explicit }.count
  }

  private func settleAndCheck(afterHisAsk spoke: Bool) async throws -> String? {
    do {
      _ = try await eventually(store, { try $0.deliveryRequests().filter(\.isOpen).count }) { $0 == 0 }
    } catch {
      return "投送一直没办完"
    }
    let state = try await state
    let board = try await store.tasks(.todo, .inProgress).flatMap(\.tasks).filter { $0.piSessionID == "x" }
    trace.append("    → x \(state.map { "\($0)" } ?? "无")，看板上挂着 x 的没做完的：\(board.map { $0.body.isEmpty ? "空" : $0.body })")
    if board.count > 1 { return "挂着 x 的没做完的顶层任务看板上有 \(board.count) 件" }
    let raw = try RawDB(fixture.url).rows(
      """
      SELECT id FROM cards WHERE piSessionID = 'x' AND todoAt IS NOT NULL AND parentID IS NULL AND completedAt IS NULL AND deletedAt IS NULL
        AND archivedAt IS NULL AND TRIM(body) = '' AND NOT isPinned AND NOT EXISTS (SELECT 1 FROM cards c WHERE c.parentID = cards.id)
      """)
    let hidden = raw.map { $0[0] }.filter { id in !board.contains { $0.id.uuidString.lowercased() == id.lowercased() } }
    if !hidden.isEmpty { return "挂着 x 的空任务读取处不出卡、宿主也没收：\(hidden)" }
    if let state, state != .ended, state != .thinking, board.isEmpty {
      return "x 活着、停着（\(state)）、手上没有没做完的事，也没休眠"
    }
    if spoke, state == .ended { return "他刚对 x 说过话、x 停下来问他：被结束了" }
    return nil
  }
}
