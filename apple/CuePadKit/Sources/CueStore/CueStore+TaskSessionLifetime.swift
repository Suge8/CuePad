import Foundation

/// 会话什么时候休眠，只有一条（规则 A）：活着的会话手上没有没做完的事、没有话在路上、又不在干活，就随任务休眠。
/// 只由它的宿主 Mac（`host`）判、宿主执行，判定只有 `need(of:)` 一处；在数据变了的那几处重新判：收到卡与投送的变化（`taskSessionEvents`）、
/// 宿主写下会话的新状态（一轮停下、接上进程，`concludeRound`）、启动与本机别的进程改了库（`settleHostedSessions`）。
/// Mac 领取随任务休眠的请求时再判一次，判不过就作罢（删掉这条），不记失败。
extension CueStore {
  enum SessionNeed: Equatable {
    /// 手上有没做完的事（或同一件事的下一步、为它开的那件马上要接着用它）：留着，正要的随任务休眠作罢。
    case keep
    /// 手上没有事、要宿主补一件（规则 2）：从没挂过任务的，与最近那件被解绑、它还在用的。正要的随任务休眠作罢。
    case fill
    /// 手上只有关掉了的事，但在干活、有话在路上、Cue 正要答它、或数据还没到齐：先不动，停下来再判。
    case wait
    /// 随任务休眠。
    case sleep
  }

  /// 最近离开这条会话的那件事是怎么离开的（`departure(of:)`）。
  enum Departure: Equatable {
    /// 做完了、仍挂着它：答完就休眠，停下来要人看就重开这一件（`reopenLast`）。
    case done(UUID)
    /// 被解绑：会话自成一件事，在用就补一件，闲着就休眠。
    case unbound
    /// 交给了别的会话、被删、被归档：休眠（在干活就等这一轮停下；停下来要人看也休眠，这件事已不归它或已被他关掉）。
    case away
  }

  func recordSessionCreationInTransaction(_ sessionID: String, from request: DeliveryRequest) throws {
    guard request.mode == .known(.start), let launch = request.launch else { return }
    if let caller = request.caller {
      try db.run(
        "UPDATE piSessionStates SET calledBy = ?, modifiedAt = ? WHERE sessionID = ? AND launchToken = ? AND calledBy IS NULL",
        [caller, stamp, sessionID, launch.token])
    }
    guard let owner = launch.createdForTaskID else { return }
    try db.run(
      "UPDATE piSessionStates SET createdForTaskID = ?, modifiedAt = ? WHERE sessionID = ? AND launchToken = ? AND createdForTaskID IS NULL",
      [owner, stamp, sessionID, launch.token])
    if request.isFromCue {
      try putMark(.tier(sessionID, .full), at: request.createdAt)
    } else if let former = try find(Card.self, request.cardID ?? owner)?.piSessionID, former != sessionID, let tier = try chosenTiers()[former] {
      // 同一件事换一条会话接着做：他（或 Cue）定过的档位跟着这件事走
      try putMark(.tier(sessionID, tier), at: request.createdAt)
    }
  }

  func requireSessionAvailable(_ sessionID: String) throws {
    if try sessionEnding(sessionID) { throw CueStoreError.sessionEnding }
  }

  /// 随任务休眠的那条结束请求已被 Mac 领去在做：这时不再给它新的话与绑定。
  func sessionEnding(_ sessionID: String) throws -> Bool {
    try db.first("""
      SELECT 1 FROM deliveryRequests AS r WHERE r.targetRef = ? AND \(DeliveryRequest.endingSQL("r")) AND NOT \(DeliveryRequest.explicitEndSQL("r"))
        AND r.status IN (\(DeliveryStatus.claimedSQL))
      """, [sessionID]) { _ in true } ?? false
  }

  func need(of session: SessionState) throws -> SessionNeed {
    let id = session.sessionID
    if let caller = session.calledBy {
      // 叫它的那条自己也要走了（正在结束、事都收尾了）就不等它真的休眠：它的 Mac 睡着时那一下迟迟不来
      if let caller = try sessionState(caller), caller.canEnd, try !ending(caller.sessionID), try need(of: caller) != .sleep { return .keep }
      // 照叫它的那句做的，没人等了，在问他的也一起收；他直接对它说的那一轮问他，照旧等他
      let asksHim = session.state == .known(.waitingForUser) && !session.servesCaller
      return try busy(session) || asksHim ? .wait : .sleep
    }
    let work = try openWork(of: [id])
    if work.keeping.contains(id) { return .keep }
    let bound = try select(Card.self, where: "\(Self.usedSession("cards", "?1")) AND todoAt IS NOT NULL", [id], orderBy: "id")
    let owner = try session.createdForTaskID.flatMap { try find(Card.self, $0) }
    if let owner, owner.piSessionID == nil, try db.first("SELECT 1 FROM cards WHERE id = ? AND \(Self.taskOpen)", [owner.id], { _ in true }) != nil,
      try launchingLeaves([owner.id]).isEmpty { return .keep }
    let held = bound + [owner].compactMap(\.self)
    guard try held.compactMap(\.parentID).allSatisfy({ try find(Card.self, $0) != nil }) else { return .wait }
    for topID in Set(try held.map { try top(of: $0.id) }) {
      guard let top = try find(Card.self, topID) else { continue }
      let steps = try select(Card.self,
        where: "id IN (SELECT value FROM json_each(?)) AND \(Self.taskOpen)", [Self.idList(try leaves(of: top).map(\.id))], orderBy: "sortKey, id")
      if let next = steps.first, next.id != top.id, next.piSessionID == nil, try launchingLeaves([next.id]).isEmpty, try sendingLeaves([next.id]).isEmpty,
        try continuableSession(for: next.id, agent: nil, ignoringEndOf: id)?.sessionID == id { return .keep }
    }
    let departure = try departure(of: session)
    switch departure {
    case nil where try !begun(session): return try busy(session) ? .wait : .sleep
    case nil, .unbound:
      if departure != nil, try !inUse(session) { return .sleep }
      // 只在 `tidyTasks` 不会收的时候补，否则两边来回：没别的没做完的事挂着它（正在开新会话的也算），且它自成一件事
      return try work.any.isEmpty && db.first("SELECT \(Self.sessionOwnsItself("?1"))", [id]) { $0.int(0) == 1 } == true ? .fill : .wait
    case .done, .away: return try busy(session) ? .wait : .sleep
    }
  }

  /// 它在这个进程里开出来（新会话、`/new`、`/clone`），或开过一轮。不是的：旧会话被叫醒只为改名、跑一条命令，没人让它干活，看板上不该冒出一件事。
  private func begun(_ session: SessionState) throws -> Bool {
    guard let process = try process(of: session.sessionID) else { return true }
    return max(session.createdAt, session.turnStartedAt ?? .distantPast) >= process.startDate
  }

  /// 这几条会话里手上有没做完的事的（`any`），与要为它留着的（`keeping`：正另开会话去做的那件马上离开，不算）。
  func openWork(of sessions: [String]) throws -> (any: Set<String>, keeping: Set<String>) {
    let open = try db.query(
      "SELECT piSessionID, id FROM cards WHERE piSessionID IN (SELECT value FROM json_each(?)) AND \(Self.taskOpen)", [JSONColumn.encode(sessions)]
    ) { (session: $0.text(0), card: $0.uuid(1)) }
    let launching = try launchingLeaves(open.map(\.card))
    return (Set(open.map(\.session)), Set(open.filter { !launching.contains($0.card) }.map(\.session)))
  }

  /// 手上没有没做完的事时，最近离开它的那件是怎么离开的（`latestDeparture`）；从没挂过任务的为 nil。空任务只在会话自成一件事
  /// （`sessionOwnsItself`）时算：被有名的事盖住、由宿主收掉的不算。没有这几样、只记在卡上用过它的（旧数据）按那张卡现在的样子算。
  func departure(of session: SessionState) throws -> Departure? {
    if let latest = try db.first(
      "SELECT id, kind FROM (\(Self.latestDeparture("?1", createdFor: "?2", empties: Self.sessionOwnsItself("?1"))))",
      [session.sessionID, session.createdForTaskID], { row -> Departure in
        switch row.text(1) {
        case "done": .done(row.uuid(0))
        case "unbound": .unbound
        default: .away
        }
      }) {
      return latest
    }
    guard let unbound = try db.first(
      "SELECT piSessionID IS NULL FROM cards WHERE \(Self.usedSession("cards", "?1")) AND todoAt IS NOT NULL ORDER BY modifiedAt DESC LIMIT 1",
      [session.sessionID], { $0.int(0) == 1 }) else { return nil }
    let spoken = try db.first("SELECT 1 FROM marks WHERE kind = ? AND subject = ?", [Mark.spokenToKind, session.sessionID]) { _ in true } ?? false
    return unbound || spoken ? .unbound : .away
  }

  /// 最近离开这条会话的那件（一行：卡的 id、kind、at），去向只在这里定：挂着它（或为它开的 `createdFor`，早已和它脱开的不算）、关掉了的事——做完的（done），
  /// 删掉、归档、项目进回收站的（away，时间取这几样里最晚的）；解绑（unbound）、交走（away）的记号（`Mark.sessionLeft`，由动手的那台在同一次写入里记）。
  /// 离开的是交走、删、归档，他之后又不带卡对它说过话（`Mark.spokenTo`）的，它自成一件事，同被解绑。同一毫秒的算之后：一个动作里先撤回、
  /// 再说（"重发"）两步会落在同一毫秒，反过来（先说、同一毫秒里交走或删掉）人做不到；同步来的记号也只有时刻可比。`empties`：空任务算不算（SQL 条件）；
  /// 不是他删的空任务（`collectedEmptyTask`，与回收站同一个认法）不算，撤回、划掉连带删的那件另记了交走。
  /// 同一刻的，卡先于记号。
  static func latestDeparture(_ session: String, createdFor: String, empties: String) -> String {
    """
    SELECT d.id, CASE WHEN d.kind = 'away' AND (SELECT modifiedAt FROM marks WHERE kind = '\(Mark.spokenToKind)' AND subject = \(session)) >= d.at
        THEN 'unbound' ELSE d.kind END AS kind
    FROM (
      SELECT id, CASE WHEN completedAt IS NOT NULL AND archivedAt IS NULL AND \(cardVisible) THEN 'done' ELSE 'away' END AS kind,
        MAX(COALESCE(completedAt, 0), COALESCE(archivedAt, 0), COALESCE(deletedAt, 0),
          COALESCE((SELECT p.deletedAt FROM projects p WHERE p.id = cards.projectID), 0)) AS at, 0 AS mark
      FROM cards WHERE todoAt IS NOT NULL AND (piSessionID = \(session) OR (id = \(createdFor) AND piSessionID IS NULL
          AND NOT EXISTS (SELECT 1 FROM json_each(COALESCE(cards.formerSessionIDs, '[]')) f WHERE f.value = \(session))))
        AND (completedAt IS NOT NULL OR archivedAt IS NOT NULL OR NOT (\(cardVisible))) AND (NOT \(emptyTask("cards")) OR (\(empties) AND NOT \(collectedEmptyTask("cards"))))
      UNION ALL
      SELECT NULL, CASE kind WHEN '\(Mark.sessionLeft(own: true))' THEN 'unbound' ELSE 'away' END, modifiedAt, 1
      FROM marks WHERE kind IN ('\(Mark.sessionLeft(own: true))', '\(Mark.sessionLeft(own: false))') AND subject = \(session)
    ) d ORDER BY d.at DESC, d.mark, d.id LIMIT 1
    """
  }

  /// 在用：在干活，或有东西等他看。
  func inUse(_ session: SessionState) throws -> Bool { try busy(session) || needsYou(session) }

  /// 在干活、有话在路上或刚送到、Cue 正要答它。宿主自己写的状态就是事实，不看在线记录（`runtimeState` 是给别的设备看的）。
  private func busy(_ session: SessionState) throws -> Bool {
    try session.state.isWorking || session.waitsForCue(cueDuty()) || talking(to: session)
  }

  /// 有话在路上，或刚送到、会话还没跟上（`caughtUp`）：等它接着这句话跑完这一轮再判。
  func talking(to session: SessionState) throws -> Bool { try pending(for: session).contains { $0.mode != .known(.start) } }

  /// 一句话已交给它的进程（或正在交、交了没回音）、这一轮没跑过：进程这时没了，这一轮就断在这里。斜杠命令不一定开一轮，不算。
  func holdsTurn(_ session: SessionState) throws -> Bool {
    try spoken(to: session).contains { request in
      request.mode != .known(.command) && !request.isWithdrawable && !session.ran(request)
        && (request.status != .known(.succeeded) || !session.caughtUp(with: request, at: timing.now()))
    }
  }

  /// 对它说的话（与开它的开场白）里还没了结的。
  func pending(for session: SessionState) throws -> [DeliveryRequest] {
    try spoken(to: session).filter { $0.isOpen || ($0.status == .known(.succeeded) && !session.caughtUp(with: $0, at: timing.now())) }
  }

  /// 对它说的话（与开它的开场白）：还在路上的，和它停下之后才有结果的。
  private func spoken(to session: SessionState) throws -> [DeliveryRequest] {
    try select(
      DeliveryRequest.self,
      where: """
        ((targetRef = ?1 AND mode IN (\(sqlList(DeliveryMode.occupying))))
            OR (mode = '\(DeliveryMode.start.rawValue)' AND \(Self.launchToken("deliveryRequests")) = ?2))
          AND (status IN (\(DeliveryStatus.openSQL))
            OR (status IN (\(sqlList([DeliveryStatus.succeeded, .unconfirmed]))) AND completedAt >= ?3))
        """, [session.sessionID, session.launchToken, session.stateSince]
    ).filter { $0.mode != .known(.start) || $0.launch?.prompt != nil }
  }

  /// 有东西等他看：在问他、出错、被打断、新回复没读、Cue 留给他回。
  private func needsYou(_ session: SessionState) throws -> Bool {
    if let state = session.state.known, state == .waitingForUser || state == .error || state == .interrupted { return true }
    return try session.isUnread(sessionMarks(session.sessionID), at: timing.now()) || session.awaitsReply(cueDuty())
  }

  /// 宿主让会话归位：一条会话只留一件事（`tidyTasks`，规则 3，结束了的会话也收）；活着的按 `need` 请随任务休眠、或把又有事做的那条作罢（规则 A）、
  /// 或补一件任务（`fillTask`，规则 2）；它叫来帮忙的跟着归位。不是这台 Mac 的会话不碰。
  func settleSession(_ sessionID: String) throws {
    guard let host, let session = try sessionState(sessionID), session.hostID == host else { return }
    try tidyTasks(of: sessionID)
    try settleHelpers(of: sessionID)
    guard session.canEnd else { return }
    switch try need(of: session) {
    case .sleep: try requestTaskSleep(session)
    case .keep: try dropTaskSleeps(of: sessionID)
    case .fill:
      try dropTaskSleeps(of: sessionID)
      guard try !ending(sessionID) else { return }
      try fillTask(of: session)
    case .wait: break
    }
  }

  func ending(_ sessionID: String, explicitly: Bool = false) throws -> Bool {
    let ending = DeliveryRequest.endingSQL("r") + (explicitly ? " AND \(DeliveryRequest.explicitEndSQL("r"))" : "")
    return try db.first("SELECT 1 FROM deliveryRequests AS r WHERE r.targetRef = ? AND \(ending)", [sessionID]) { _ in true } ?? false
  }

  /// 这台 Mac 上所有活着的会话各判一次：启动时，与本机别的进程（命令行、Cue 的工具）改了卡或投送之后。
  func settleHostedSessions() throws {
    guard let host else { return }
    // `+hostID`：同 reconcileSessionStates，走 state 索引只读没结束的那几条
    let live = try db.query("SELECT sessionID FROM piSessionStates WHERE +hostID = ? AND \(WorkState.outsideSQL([.ended]))", [host]) { $0.text(0) }
    for session in live { try settleSession(session) }
  }

  private func requestTaskSleep(_ session: SessionState) throws {
    guard try !ending(session.sessionID) else { return }
    let last = try db.first(
      "SELECT id FROM cards WHERE piSessionID = ? AND todoAt IS NOT NULL ORDER BY COALESCE(completedAt, archivedAt, deletedAt, 0) DESC, id LIMIT 1",
      [session.sessionID]) { $0.uuid(0) }
    let owner = try session.createdForTaskID ?? last.map(top(of:))
    _ = try insertDelivery(
      DeliveryRequest.EndKind.task(createdFor: owner).stored, to: SendTarget(kind: .piSession, name: session.title, ref: session.sessionID),
      on: session.hostID, mode: .end, origin: nil)
  }

  private func dropTaskSleeps(of sessionID: String) throws {
    _ = try removeDeliveries(
      where: """
        targetRef = ? AND mode = '\(DeliveryMode.end.rawValue)' AND content <> '\(DeliveryRequest.EndKind.explicitContent)'
          AND status IN (\(DeliveryStatus.waitingSQL)) AND handledBy IS NULL
        """, [sessionID])
  }

  /// Mac 领取随任务休眠的请求时：此刻还该休眠才执行；不该了（又有事做、又在干活或有话在路上）就作罢，等宿主下一次判。
  func stillSleeps(_ request: DeliveryRequest) throws -> Bool {
    guard case .task = request.end, let sessionID = request.target.ref else { return true }
    guard let session = try sessionState(sessionID), session.canEnd, try need(of: session) == .sleep else {
      _ = try removeDeliveries(where: "id = ?", [request.id])
      return false
    }
    return true
  }

  /// 宿主写下一条会话的新状态之后（`previous` 是写之前的）：这一轮停下了（不分谁开的、怎么停的），停下来问他、出错、被打断的要他看
  /// （`reopenLast`；留给 Cue 答的问题不算，Cue 答完这一轮接着跑；明确让它结束的不算，断在这里是结束带来的），答完了的不重开；之后按 `need` 归位。
  func concludeRound(of sessionID: String, after previous: WorkState?) throws {
    guard let host, let session = try sessionState(sessionID), session.hostID == host else { return }
    if let state = session.state.known, state.isStopped, let previous, previous != .ended, previous != state,
      state == .waitingForUser || state == .error || state == .interrupted, try !session.waitsForCue(cueDuty()) && !ending(sessionID, explicitly: true) {
      try reopenLast(in: sessionID)
    }
    try settleSession(sessionID)
  }

  /// 完成这件（或这一步）之后手上没有别的没做完的事、也没有话正送进去、会随它休眠的活会话（宿主之后按 `need` 收）。
  public func sessionsFreed(byCompleting task: UUID) throws -> [SessionState] {
    guard let card = try find(Card.self, task), card.isTask, let top = try find(Card.self, try self.top(of: task)) else { return [] }
    let done = Set(try db.query("SELECT id FROM cards WHERE id IN (\(Self.subtree(from: "SELECT ?")))", [task]) { $0.uuid(0) })
    guard try leaves(of: top).allSatisfy({ $0.completedAt != nil || done.contains($0.id) }) else { return [] }
    let sessions = try db.query(
      """
      SELECT DISTINCT piSessionID FROM cards WHERE piSessionID IS NOT NULL AND id IN (\(Self.subtree(from: "SELECT ?1")))
        AND NOT EXISTS (SELECT 1 FROM cards c WHERE c.piSessionID = cards.piSessionID AND \(Self.taskOpen) AND c.id NOT IN (\(Self.subtree(from: "SELECT ?1"))))
        AND NOT EXISTS (
          SELECT 1 FROM deliveryRequests r WHERE r.targetRef = cards.piSessionID AND r.mode IN (\(sqlList(DeliveryMode.occupying))) AND r.status IN (\(DeliveryStatus.openSQL)))
      """, [top.id]) { $0.text(0) }
    return try sessionStates(sessions).values.filter(\.canEnd).sorted { $0.sessionID < $1.sessionID }
  }

  /// 这件事（连同子任务）绑着的活会话。
  public func sessionsBound(to task: UUID) throws -> [SessionState] {
    let sessions = try db.query(
      "SELECT DISTINCT piSessionID FROM cards WHERE piSessionID IS NOT NULL AND id IN (\(Self.subtree(from: "SELECT ?")))", [task]) { $0.text(0) }
    return try sessionStates(sessions).values.filter(\.canEnd).sorted { $0.sessionID < $1.sessionID }
  }
}
