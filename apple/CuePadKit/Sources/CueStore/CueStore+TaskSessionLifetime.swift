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
    /// 做完了、仍挂着它：答完就休眠，停下来要人看就重开这一件（`reopenForYou`）。
    case done(UUID)
    /// 被解绑：会话自成一件事，在用就补一件，闲着就休眠。
    case unbound
    /// 交给了别的会话、被删、被归档：休眠（在干活就等这一轮停下；停下来要人看也休眠，这件事已不归它或已被他关掉）。
    case away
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
    let open = try db.query("SELECT id FROM cards WHERE piSessionID = ? AND \(Self.taskOpen)", [id]) { $0.uuid(0) }
    if try open.count > launchingLeaves(open).count { return .keep }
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
    switch try departure(of: session) {
    case nil: return .fill
    case .unbound: return try inUse(session) ? .fill : .sleep
    case .done, .away: return try busy(session) ? .wait : .sleep
    }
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

  /// 最近离开这条会话的那件（一行：卡的 id、kind、at），去向只在这里定：挂着它（或为它开的 `createdFor`）、关掉了的事——做完的（done），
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
      FROM cards WHERE todoAt IS NOT NULL AND (piSessionID = \(session) OR (id = \(createdFor) AND piSessionID IS NULL))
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
  private func talking(to session: SessionState) throws -> Bool {
    try select(
      DeliveryRequest.self,
      where: """
        targetRef = ? AND mode IN (\(sqlList(DeliveryMode.spoken)))
          AND (status IN (\(DeliveryStatus.openSQL)) OR (status = '\(DeliveryStatus.succeeded.rawValue)' AND completedAt >= ?))
        """, [session.sessionID, session.stateSince]
    ).contains { $0.isOpen || !session.caughtUp(with: $0, at: timing.now()) }
  }

  /// 有东西等他看：在问他、出错、被打断、新回复没读、Cue 留给他回。
  private func needsYou(_ session: SessionState) throws -> Bool {
    if let state = session.state.known, state == .waitingForUser || state == .error || state == .interrupted { return true }
    return try session.isUnread(sessionMarks(session.sessionID), at: timing.now()) || session.awaitsReply(cueDuty())
  }

  /// 宿主让会话归位：一条会话只留一件事（`tidyTasks`，规则 3，结束了的会话也收）；活着的按 `need` 请随任务休眠、或把又有事做的那条作罢（规则 A）、
  /// 或补一件任务（`fillTask`，规则 2）。不是这台 Mac 的会话不碰。
  func settleSession(_ sessionID: String) throws {
    guard let host, let session = try sessionState(sessionID), session.hostID == host else { return }
    try tidyTasks(of: sessionID)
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
      on: session.hostID, mode: .end, cue: false)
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

  /// 宿主的会话里，判定随别的东西变、却没有写入它们的：
  /// - 在问他、题归 Cue 答的（`waitsForCue`，读当下的值班状态与档位）：规则 A 的"Cue 正要答，先不动"。
  /// - 斜杠命令刚送到、还在等它开工的（`caughtUp`）：等过了宽限就算了结。说的话等的是状态变化，那是写入，不用跟。
  public struct HostWatch: Equatable, Sendable {
    public var waitingForCue: Set<String> = []
    public var catchingUp: Set<String> = []
  }

  /// 宿主 Mac 上的 App 起它，一直跟着 `HostWatch`（Cue 的 Mac 离线、送到之后的宽限都按到期时刻重读）：
  /// 掉出"题归 Cue 答"、还在问他的（他关掉 Cue、Cue 出错、Cue 的 Mac 离线、档位改了），题归他了，按一轮停下来问他那样重开（`reopenForYou`）再归位；
  /// 掉出"刚送到"的再归位。从 `initial`（之前读到的 `hostWatch`）比起；App 没开时发生的变化不在其中（那时这台 Mac 不在，启动时按 `need` 归位）。
  public nonisolated func followHostedSessions(from initial: HostWatch) async throws {
    guard let host else { return }
    var watched = initial
    for try await now in observe(after: initial, { try $0.hostWatch(on: host) }) {
      let handed = watched.waitingForCue.subtracting(now.waitingForCue)
      let caught = watched.catchingUp.subtracting(now.catchingUp)
      watched = now
      if !handed.isEmpty || !caught.isEmpty { try await rejudge(handedFromCue: handed, caughtUp: caught) }
    }
  }

  /// `host` 显式传：订阅重读走的是另一个不带宿主身份的读连接。只认停下来问他的那几行（`narrow`）：别的会话一轮里每一步改状态不叫它重读。
  public func hostWatch(on host: String) throws -> HostWatch {
    let duty = try cueDuty(), now = timing.now()
    let waiting = WorkState.waitingForUser.rawValue
    let asking = try narrow(.piSessionStates, column: "state", candidates: "+hostID = ? AND state = '\(waiting)'", arguments: [host], to: { $0 == waiting }) {
      try sessions($0)
    }
    let delivered = try select(
      DeliveryRequest.self,
      where: "hostID = ? AND mode = '\(DeliveryMode.command.rawValue)' AND status = '\(DeliveryStatus.succeeded.rawValue)' AND completedAt > ?",
      [host, now.addingTimeInterval(-DeliveryRequest.startGrace)])
    let sessions = try sessionStates(delivered.compactMap(\.target.ref))
    var watch = HostWatch(waitingForCue: Set(asking.filter { $0.waitsForCue(duty) }.map(\.sessionID)))
    for request in delivered {
      guard let id = request.target.ref, let session = sessions[id], session.hostID == host, !session.caughtUp(with: request, at: now) else { continue }
      watch.catchingUp.insert(id)
      expire(at: (request.completedAt ?? request.createdAt).addingTimeInterval(DeliveryRequest.startGrace))
    }
    return watch
  }

  private func rejudge(handedFromCue handed: Set<String>, caughtUp caught: Set<String>) throws {
    try write {
      let duty = try cueDuty()
      for id in handed.sorted() {
        guard let session = try sessionState(id), session.state == .known(.waitingForUser), !session.waitsForCue(duty) else { continue }
        try reopenForYou(id)
      }
      for id in handed.union(caught).sorted() { try settleSession(id) }
    }
  }

  /// 要他看这条会话（一轮停下来问他、出错、被打断，或 Cue 留给他回），它手上却没有没做完的事：最近离开它的那件是做完的（`departure`）就重开它，进等你；
  /// 被解绑的不重开（宿主随后补一件）；交走、删了、归档的不重开（随后休眠）。
  func reopenForYou(_ sessionID: String) throws {
    guard try db.first("SELECT 1 FROM cards WHERE piSessionID = ? AND \(Self.taskOpen)", [sessionID], { _ in true }) == nil,
      let session = try sessionState(sessionID), case .done(let task) = try departure(of: session) else { return }
    try reopen([task])
    try beginTask(task, at: stamp)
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
