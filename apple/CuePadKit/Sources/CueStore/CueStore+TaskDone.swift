import CueText
import Foundation

extension CueStore {
  @discardableResult
  public func finishTask(_ task: UUID, evidence: [String], shots: [CueShot] = [], answeredRequests: [UUID]? = []) throws -> (report: CueMessage?, ended: [DeliveryRequest]) {
    try write {
      try checkStepsDone(task)
      try checkShots(shots)
      guard let card = try find(Card.self, task) else { throw CueStoreError.notFound }
      let finished = card.status != .done
      _ = try applyStatus(task, .done)
      let ended = try endUnusedSessions(of: task, cue: true)
      guard finished, card.parentID == nil else { return (nil, ended) }
      return (try insertCueMessage(.cue, shown: CueReport.text(task: card.heading, evidence: evidence), shots: shots, task: task, answeredRequests: answeredRequests), ended)
    }
  }

  private func checkStepsDone(_ task: UUID) throws {
    let card = try requireTask(task)
    let remaining = try leaves(of: card).filter { $0.id != task && $0.completedAt == nil }.count
    guard remaining == 0 else { throw CueStoreError.stepsRemaining(remaining) }
  }

  @discardableResult
  public func completeTask(_ id: UUID) throws -> TaskStatus {
    try write {
      guard let card = try find(Card.self, id) else { throw CueStoreError.notFound }
      guard let current = card.status else { throw CueStoreError.notATask }
      guard current != .done else { return .done }
      return try applyStatus(id, .done)
    }
  }

  public func completeTask(_ id: UUID, sleepingAt moment: Speech.Moment) throws -> (status: TaskStatus, unreached: [SessionState]) {
    try write { try completeSleeping(id, at: moment) }
  }

  private func completeSleeping(_ id: UUID, at moment: Speech.Moment) throws -> (status: TaskStatus, unreached: [SessionState]) {
    guard let card = try find(Card.self, id) else { throw CueStoreError.notFound }
    guard let current = card.status else { throw CueStoreError.notATask }
    let status = current == .done ? .done : try applyStatus(id, .done)
    guard status == .done else { return (status, []) }
    try reconcileTaskSessionEvents()
    var unreached: [SessionState] = []
    for session in try sessionsFreed(byCompleting: id) {
      if try macKnownOff(session.hostID, at: moment) != nil {
        unreached.append(session)
      } else {
        _ = try requestControl(
          .end, of: SendTarget(kind: .piSession, name: session.title, ref: session.sessionID), on: session.hostID, cue: false,
          content: DeliveryRequest.EndKind.explicit.stored)
      }
    }
    return (status, unreached)
  }

  public func sessionsEnding(byCompleting task: UUID, at moment: Speech.Moment) throws -> Set<String> {
    struct Rehearsed: Error { let sessions: Set<String> }
    do {
      _ = try db.transaction {
        let unreached = try completeSleeping(task, at: moment).unreached
        let ending = try db.query("SELECT DISTINCT r.targetRef FROM deliveryRequests AS r WHERE \(DeliveryRequest.endingSQL("r"))") { $0.text(0) }
        throw Rehearsed(sessions: Set(ending).union(unreached.map(\.sessionID)))
      }
    } catch let rehearsed as Rehearsed {
      return rehearsed.sessions
    }
    return []
  }

  public func uncompleteTask(_ id: UUID, completedAt time: Date) throws {
    try write {
      guard let card = try find(Card.self, id), card.completedAt == time, card.archivedAt == nil, card.deletedAt == nil else {
        throw CueStoreError.changedSinceUndo
      }
      let now = stamp
      try db.run(
        "UPDATE cards SET completedAt = NULL, modifiedAt = ?1 WHERE id IN (\(Self.subtree(from: "SELECT ?2"))) AND completedAt = ?3 AND archivedAt IS NULL",
        [now, id, time])
      try db.run(
        "UPDATE cards SET startedAt = NULL, modifiedAt = ?1 WHERE id IN (SELECT value FROM json_each(?2)) AND startedAt = ?3 AND completedAt IS NULL",
        [now, Self.idList(try ancestors(of: id)), time])
    }
  }

  public func reopenTask(_ id: UUID) throws {
    try write { try reopen([id]) }
  }

  /// 他对会话说的话重开哪件事：带着任务卡的话是给那张卡的，只重开那张卡自己；不带卡的，会话手上没有没做完的事时重开它最近做完的那一件。
  /// Cue 的话与改设置不重开。`before`：Mac 领取时只重开说这句话之前做完的（之后才完成的是他说完话又点的完成）。
  func reopenTasks(spokenBy request: DeliveryRequest, before: Date? = nil) throws {
    guard !request.isFromCue, let mode = request.mode.known, DeliveryMode.spoken.contains(mode), request.target.kind == .known(.piSession),
      let session = request.target.ref else { return }
    if let card = request.cardID {
      guard try link(of: card)?.isTask == true, let done = try find(Card.self, card)?.completedAt, before.map({ done < $0 }) ?? true else { return }
      try reopen([card])
      try beginTask(card, at: stamp)
    } else {
      try reopenTasks(spokenToIn: session, before: before)
    }
  }

  private func reopenTasks(spokenToIn session: String, before: Date?) throws {
    guard try db.first("SELECT 1 FROM cards WHERE piSessionID = ? AND \(Self.taskOpen)", [session], { _ in true }) == nil else { return }
    let done = try db.query(
      """
      SELECT id FROM cards WHERE piSessionID = ?1 AND completedAt IS NOT NULL AND (?2 IS NULL OR completedAt < ?2) AND \(Self.cardVisible)
      ORDER BY completedAt DESC, startedAt DESC, id LIMIT 1
      """, [session, before]) { $0.uuid(0) }
    try reopen(done)
    let now = stamp
    for task in done { try beginTask(task, at: now) }
  }

  private func explicitlyEnding(_ sessionID: String) throws -> Bool {
    try db.first(
      "SELECT 1 FROM deliveryRequests AS r WHERE r.targetRef = ? AND \(DeliveryRequest.endingSQL("r")) AND \(DeliveryRequest.explicitEndSQL("r"))", [sessionID]
    ) { _ in true } ?? false
  }

  func reopen(_ tasks: [UUID]) throws {
    let chains = try tasks.map { [$0] + (try ancestors(of: $0)) }
    let done = try select(
      Card.self, where: "id IN (SELECT value FROM json_each(?)) AND todoAt IS NOT NULL AND completedAt IS NOT NULL",
      [Self.idList(chains.flatMap { $0 })])
    guard !done.isEmpty else { return }
    let reopened = Set(done.map(\.id))
    try db.run(
      "UPDATE cards SET completedAt = NULL, modifiedAt = ? WHERE id IN (SELECT value FROM json_each(?))", [stamp, Self.idList(reopened)])
    try setArchived(chains.filter { !reopened.isDisjoint(with: $0) }.map { $0.last! }, at: nil)
  }

  @discardableResult
  func endUnusedSessions(of task: UUID, cue: Bool) throws -> [DeliveryRequest] {
    guard let card = try find(Card.self, task), card.isTask else { return [] }
    let sessions = try db.query(
      """
      SELECT piSessionID FROM cards WHERE piSessionID IS NOT NULL AND (id = ?1 OR id IN (\(Self.subtree(from: "SELECT ?2"))))
      UNION SELECT sessionID FROM piSessionStates WHERE createdForTaskID IN (\(Self.subtree(from: "SELECT ?2", includingDeleted: true)))
      """, [task, try top(of: task)]
    ) { $0.text(0) }
    return try sessions.compactMap { sessionID in
      guard let state = try sessionState(sessionID) else { return nil }
      return try endWithItsTask(state, owner: try state.createdForTaskID ?? top(of: task), cue: cue)
    }
  }

  /// 请会话随它的任务休眠（`EndKind.task`）：判定是 `taskSessionCanEnd`，Mac 执行前再按它判一次（`permitsTaskSessionEnd`）；已在点名结束的不另请。
  private func endWithItsTask(_ state: SessionState, owner: UUID, cue: Bool) throws -> DeliveryRequest? {
    guard try !explicitlyEnding(state.sessionID), try taskSessionCanEnd(state) else { return nil }
    return try requestControl(.end, of: SendTarget(kind: .piSession, name: state.title, ref: state.sessionID), on: state.hostID, cue: cue,
      content: DeliveryRequest.EndKind.task(createdFor: owner).stored)
  }

  /// 宿主写下 Cue 发起的一轮了结（`alert`）之后，规则 4 在这里守，不靠 Cue 记得收：
  /// - 答完了，它手上的事都已收尾（Cue 叫醒了做完的事的会话）：随任务休眠；
  /// - 停下来问他（不是留给 Cue 答的），手上却没有没做完的事：要他处理，这件事就没做完，重开它最近做完的那一件，进等你。
  /// 他自己说的话在写投送时已重开了那件事（`reopenTasks`）；已有结束请求在路上的不动。
  func concludeRound(of sessionID: String, _ alert: AlertKind) throws {
    guard let session = try sessionState(sessionID), session.turnOpener?.cue == true,
      try db.first("SELECT 1 FROM deliveryRequests AS r WHERE r.targetRef = ? AND \(DeliveryRequest.endingSQL("r"))", [sessionID], { _ in true }) == nil
    else { return }
    switch alert {
    case .settled:
      let last = try db.first(
        "SELECT id FROM cards WHERE piSessionID = ? AND completedAt IS NOT NULL AND \(Self.cardVisible) ORDER BY completedAt DESC LIMIT 1", [sessionID]
      ) { $0.uuid(0) }
      guard let owner = try session.createdForTaskID ?? last.map(top(of:)) else { return }
      _ = try endWithItsTask(session, owner: owner, cue: false)
    case .waitingForUser:
      if !session.waitsForCue(try cueDuty()) { try reopenTasks(spokenToIn: sessionID, before: nil) }
    case .awaitsReply: break
    }
  }

  public func workingLeaf(of task: UUID) throws -> Card {
    try requireTask(task)
    guard let leaf = try find(Card.self, try homeLeaf(task)) else { throw CueStoreError.notFound }
    return leaf
  }

  public func topTask(of task: UUID) throws -> UUID {
    try requireTask(task)
    return try top(of: task)
  }

  func requireLeaf(_ leaf: UUID) throws -> Card {
    let card = try requireTask(leaf)
    guard try homeLeaf(leaf) == leaf else { throw CueStoreError.notALeaf }
    return card
  }

  @discardableResult
  private func requireTask(_ id: UUID) throws -> Card {
    guard let card = try find(Card.self, id), card.deletedAt == nil else { throw CueStoreError.notFound }
    guard card.isTask else { throw CueStoreError.notATask }
    return card
  }

  func leaves(of task: Card) throws -> [Card] {
    let steps = try select(Card.self, where: "parentID = ? AND todoAt IS NOT NULL AND deletedAt IS NULL", [task.id], orderBy: "sortKey, id")
    return steps.isEmpty ? [task] : steps
  }
}
