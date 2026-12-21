import Foundation

/// 会话什么时候休眠，只有一条（规则 A）：活着的会话手上没有没做完的事、没有话在路上、又不在干活，就随任务休眠。
/// 只由它的宿主 Mac（`host`）判、宿主执行，判定只有 `need(of:)` 一处；在数据变了的那几处重新判：收到卡与投送的变化（`taskSessionEvents`）、
/// 宿主写下会话的新状态（一轮停下、接上进程，`concludeRound`）、启动与本机别的进程改了库（`settleHostedSessions`）。
/// Mac 领取随任务休眠的请求时再判一次，判不过就作罢（删掉这条），不记失败。
extension CueStore {
  enum SessionNeed: Equatable {
    /// 手上有没做完的事（或同一件事的下一步、为它开的那件马上要接着用它、宿主正要给它补一件）：留着，正要的随任务休眠作罢。
    case keep
    /// 手上只有关掉了的事，但在干活、有话在路上、Cue 正要答它、或数据还没到齐：先不动，停下来再判。
    case wait
    /// 随任务休眠。
    case sleep
  }

  func recordSessionCreationInTransaction(_ sessionID: String, from request: DeliveryRequest) throws {
    guard request.mode == .known(.start), let launch = request.launch, let owner = launch.createdForTaskID else { return }
    try db.run(
      "UPDATE piSessionStates SET createdForTaskID = ?, modifiedAt = ? WHERE sessionID = ? AND launchToken = ? AND createdForTaskID IS NULL",
      [owner, stamp, sessionID, launch.token])
    if request.isFromCue { try putMark(.tier(sessionID, .full), at: request.createdAt) }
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
    guard session.canEnd else { return .keep }
    let id = session.sessionID
    let bound = try select(Card.self, where: "\(Self.usedSession("cards", "?1")) AND todoAt IS NOT NULL", [id], orderBy: "id")
    let open = try db.query("SELECT id FROM cards WHERE piSessionID = ? AND \(Self.taskOpen)", [id]) { $0.uuid(0) }
    if try open.count > launchingLeaves(open).count { return .keep }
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
    if try needsTask(session) { return .keep }
    if bound.isEmpty && owner == nil { return .wait }
    return try busy(session) ? .wait : .sleep
  }

  /// 宿主要给它补一件任务（`fillTask`，规则 2）：活着、手上没有自己的任务（`ownsTask`），且从没挂过任务（不论在不在用：
  /// 他刚开、还没说话的也算），或挂过的都交走、解除了而它还在用。挂过任务、手上只剩关掉了的事的不补，按规则 A 收。
  func needsTask(_ session: SessionState) throws -> Bool {
    guard try !ownsTask(session) else { return false }
    let used = try db.first("SELECT 1 FROM cards WHERE \(Self.usedSession("cards", "?1")) AND todoAt IS NOT NULL", [session.sessionID]) { _ in true } ?? false
    return try (!used && session.createdForTaskID == nil) || inUse(session)
  }

  /// 手上有自己的任务（没做完的或关掉了的）：挂着它的，或为它开、还没挂上（含已删）的那件。挂过的都交走、解除了的不算。
  func ownsTask(_ session: SessionState) throws -> Bool {
    try db.first(
      "SELECT 1 FROM cards WHERE todoAt IS NOT NULL AND (piSessionID = ?1 OR (id = ?2 AND piSessionID IS NULL))",
      [session.sessionID, session.createdForTaskID]) { _ in true } ?? false
  }

  /// 在用：在干活，或有东西等他看。
  func inUse(_ session: SessionState) throws -> Bool { try busy(session) || needsYou(session) }

  /// 在干活、有话在路上或刚送到、Cue 正要答它。宿主自己写的状态就是事实，不看在线记录（`runtimeState` 是给别的设备看的）。
  private func busy(_ session: SessionState) throws -> Bool {
    try session.state.isWorking || session.waitsForCue(cueDuty()) || talking(to: session)
  }

  /// 有话在路上，或刚送到、会话还没报上开工（送到在它这一状态之后）：等它接着这句话跑完这一轮再判。
  private func talking(to session: SessionState) throws -> Bool {
    try db.first(
      """
      SELECT 1 FROM deliveryRequests WHERE targetRef = ? AND mode IN (\(sqlList(DeliveryMode.spoken)))
        AND (status IN (\(DeliveryStatus.openSQL)) OR (status = '\(DeliveryStatus.succeeded.rawValue)' AND completedAt >= ?))
      """, [session.sessionID, session.stateSince]) { _ in true } ?? false
  }

  /// 有东西等他看：在问他、出错、被打断、新回复没读、Cue 留给他回。
  private func needsYou(_ session: SessionState) throws -> Bool {
    if let state = session.state.known, state == .waitingForUser || state == .error || state == .interrupted { return true }
    return try session.isUnread(sessionMarks(session.sessionID), at: timing.now()) || session.awaitsReply(cueDuty())
  }

  /// 宿主让会话归位：收掉被有名任务盖住的空任务（规则 3）；按 `need` 请随任务休眠、或把又有事做的那条作罢（规则 A）；
  /// 不在休眠路上的，在用却没任务就补一件（`fillTask`，规则 2）。不是这台 Mac 的会话不碰。
  func settleSession(_ sessionID: String) throws {
    guard let host, let session = try sessionState(sessionID), session.hostID == host, session.canEnd else { return }
    try dropShadowedEmptyTasks(of: sessionID)
    switch try need(of: session) {
    case .sleep: try requestTaskSleep(session)
    case .keep: try dropTaskSleeps(of: sessionID)
    case .wait: break
    }
    guard try !ending(sessionID) else { return }
    try fillTask(of: session)
  }

  func ending(_ sessionID: String) throws -> Bool {
    try db.first("SELECT 1 FROM deliveryRequests AS r WHERE r.targetRef = ? AND \(DeliveryRequest.endingSQL("r"))", [sessionID]) { _ in true } ?? false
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
    guard let session = try sessionState(sessionID), try need(of: session) == .sleep else {
      _ = try removeDeliveries(where: "id = ?", [request.id])
      return false
    }
    return true
  }

  /// 宿主写下一条会话的新状态之后（`previous` 是写之前的）：这一轮停下了（不分谁开的、怎么停的），停下来问他、出错、被打断的要他看
  /// （`reopenForYou`；留给 Cue 答的问题不算，Cue 答完这一轮接着跑），答完了的不重开；之后按 `need` 归位。
  func concludeRound(of sessionID: String, after previous: WorkState?) throws {
    guard let host, let session = try sessionState(sessionID), session.hostID == host else { return }
    if let state = session.state.known, state.isStopped, let previous, previous != .ended, previous != state,
      state == .waitingForUser || state == .error || state == .interrupted, try !session.waitsForCue(cueDuty()) {
      try reopenForYou(sessionID)
    }
    try settleSession(sessionID)
  }

  /// 要他看这条会话（一轮停下来问他、出错、被打断，或 Cue 留给他回），它手上却没有没做完的事：最近收尾的那件是"已完成"的就重开它，进等你；
  /// 已删、已归档、没有可重开的不重开（随后按 `need` 休眠）。
  func reopenForYou(_ sessionID: String) throws {
    guard try db.first("SELECT 1 FROM cards WHERE piSessionID = ? AND \(Self.taskOpen)", [sessionID], { _ in true }) == nil,
      let latest = try db.first(
        """
        SELECT id, completedAt IS NOT NULL AND archivedAt IS NULL AND \(Self.cardVisible) FROM cards WHERE piSessionID = ? AND todoAt IS NOT NULL
        ORDER BY MAX(COALESCE(completedAt, 0), COALESCE(archivedAt, 0), COALESCE(deletedAt, 0)) DESC, id LIMIT 1
        """, [sessionID], { (id: $0.uuid(0), done: $0.int(1) == 1) }),
      latest.done else { return }
    try reopen([latest.id])
    try beginTask(latest.id, at: stamp)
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
          SELECT 1 FROM deliveryRequests r WHERE r.targetRef = cards.piSessionID AND r.mode IN (\(sqlList(DeliveryMode.spoken))) AND r.status IN (\(DeliveryStatus.openSQL)))
      """, [top.id]) { $0.text(0) }
    return try sessionStates(sessions).values.filter(\.canEnd).sorted { $0.sessionID < $1.sessionID }
  }

  /// 这件事（连同子任务）绑着的活会话。
  public func sessionsBound(to task: UUID) throws -> [SessionState] {
    let sessions = try db.query(
      "SELECT DISTINCT piSessionID FROM cards WHERE piSessionID IS NOT NULL AND id IN (\(Self.subtree(from: "SELECT ?")))", [task]) { $0.text(0) }
    return try sessionStates(sessions).values.filter(\.canEnd).sorted { $0.sessionID < $1.sessionID }
  }

  func sessionInUse(_ sessionID: String) throws -> Bool {
    let open = try db.query("SELECT id FROM cards WHERE piSessionID = ? AND \(Self.taskOpen)", [sessionID]) { $0.uuid(0) }
    if try open.count > launchingLeaves(open).count { return true }
    return try db.first(
      "SELECT 1 FROM deliveryRequests WHERE targetRef = ? AND mode IN (\(sqlList(DeliveryMode.spoken))) AND status IN (\(DeliveryStatus.openSQL))",
      [sessionID]) { _ in true } ?? false
  }
}
