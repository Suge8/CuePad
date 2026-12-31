import Foundation

extension CueStore {
  func actionableDeliveries(for host: String) throws -> [DeliveryRequest] {
    try write {
      try db.run("""
        UPDATE deliveryRequests SET serverAt = createdAt
        WHERE hostID = ? AND serverAt IS NULL AND status IN (\(DeliveryStatus.waitingSQL))
        """, [host])
      return try pendingDeliveries(for: host)
    }
  }

  func pendingDeliveries(for host: String) throws -> [DeliveryRequest] {
    try select(
      DeliveryRequest.self, where: "status IN (\(DeliveryStatus.waitingSQL)) AND hostID = ?", [host],
      orderBy: "CASE WHEN mode = 'withdraw' THEN 0 ELSE 1 END, createdAt, rowid")
  }

  func claimDelivery(_ id: UUID, host: String, until deadline: Date) throws -> DeliveryRequest? {
    try write {
      try db.run(
        """
        UPDATE deliveryRequests AS r SET status = 'executing', handledBy = ?, deadlineAt = ?, failure = NULL,
          modifiedAt = MAX(modifiedAt + 1, ?) WHERE id = ? AND status IN (\(DeliveryStatus.waitingSQL))
          AND serverAt IS NOT NULL AND NOT (\(Self.overdueDelivery(at: "?")))
          AND NOT (\(Self.abandonedDelivery))
        """, [host, deadline, stamp, id, timing.now()])
      guard db.changes > 0, var claimed = try find(DeliveryRequest.self, id), try stillSleeps(claimed) else { return nil }
      try reopenTasks(spokenBy: claimed, before: claimed.createdAt)
      try noteYourStop(claimed, done: false)
      if claimed.mode == .known(.end) {
        claimed.coveredEndRequests = [claimed.id]
        if claimed.end == .explicit, let session = claimed.target.ref {
          claimed.coveredEndRequests.formUnion(try db.query("""
            SELECT id FROM deliveryRequests AS r WHERE \(DeliveryRequest.endingSQL("r")) AND r.targetRef = ? AND r.hostID = ? AND r.handledBy = ?
              AND r.status IN (\(DeliveryStatus.claimedSQL))
            """, [session, host, host]) { $0.uuid(0) })
        }
      }
      return claimed
    }
  }

  /// 他撤回或划掉的：删掉那条请求，为它建的空任务没用上会话就一起删。带着卡的是删卡时撤的开会话请求（`withdrawUnclaimedLaunches`）：
  /// 只撤请求。那句话删卡的那台在删的同一次写入里已写回卡上、随卡同步过来；这里再写一次会晚于删卡，后写的赢，删掉的那件回到看板。
  func settleWithdrawal(_ request: DeliveryRequest, on host: String) throws {
    try write {
      guard try find(DeliveryRequest.self, request.id)?.status == request.status else { return }
      let target = try UUID(uuidString: request.content).flatMap { try find(DeliveryRequest.self, $0) }
      let removed: Bool
      if request.cardID != nil, let launch = target, launch.mode == .known(.start) {
        removed = try removeUnstartedDelivery(launch.id, locallyOn: host)
      } else {
        removed = try target.map {
          try removeUnstartedDelivery($0.id, locallyOn: host, withdrawn: true) || removeFailedDelivery($0.id, withdrawn: true)
        } ?? false
      }
      try applyDeliveryOutcome(request, removed ? .succeeded : .failed(DeliveryRequest.withdrawRefused), at: timing.now())
    }
  }

  func finishDelivery(_ request: DeliveryRequest, _ outcome: DeliveryOutcome, at completed: Date, resuming: Bool = false) throws {
    try write { try applyDeliveryOutcome(request, outcome, at: completed, resuming: resuming) }
  }

  private func applyDeliveryOutcome(_ request: DeliveryRequest, _ outcome: DeliveryOutcome, at completed: Date, resuming: Bool = false) throws {
    let id = request.id
    let (status, reason, deadline) = request.progress(after: outcome, at: completed, resuming: resuming)
    var replied: String?
    switch outcome {
    case .fetched(let detail):
      var asked = LiveStepRequest(stored: request.content)
      asked?.reply = detail
      replied = asked?.stored
    case .loginPage(let page):
      var asked = request.login
      asked?.page = page
      replied = asked?.stored
    case .succeeded, .confirming, .failed, .unconfirmed: break
    }
    try db.run(
      """
      UPDATE deliveryRequests SET status = ?, failure = ?, completedAt = ?, deadlineAt = ?, content = COALESCE(?, content),
        modifiedAt = MAX(modifiedAt + 1, ?)
      WHERE id = ? AND status = ? AND status != ?
      """, [status.rawValue, reason?.stored, status == .confirming ? nil as Date? : completed, deadline, replied, stamp, id, request.status.rawValue,
            status.rawValue])
    guard db.changes > 0 else { return }
    try noteYourStop(request, done: true)
    if status == .failed { try revertHandoff(request) }
    guard status == .succeeded else { return }
    try reconcileDeliveredCards(deliveries: [id])
    guard let request = try find(DeliveryRequest.self, id), !request.isFromCue, let answer = request.answer, let session = request.target.ref
    else { return }
    let seq = try db.first("SELECT MAX(seq) FROM piMessages WHERE sessionID = ?", [session]) { $0.isNull(0) ? 0 : $0.int(0) } ?? 0
    _ = try insertMessage(
      ChatMessage(
        sessionID: session, entryID: "answer/\(id.uuidString.lowercased())", seq: seq, role: .answer, text: answer.value.said, at: request.createdAt,
        deliveryID: id, question: answer.question, shownText: answer.value.shown))
  }

  /// 他叫停会话（`Mark.stopped`）：领走请求时记，会话停下之前别处就认得出；办完时手上已换了一件（他刚说的那句这时才算开了轮）就连它一起记，
  /// 还是那一件不再记，免得盖掉他这期间重新选的档。过期没领走的什么都没停，不记。不看停没停成：等不到确认的多半随后也停了。
  private func noteYourStop(_ request: DeliveryRequest, done: Bool) throws {
    guard request.mode == .known(.stop), request.origin == nil, request.status.known.map(DeliveryStatus.claimed.contains) == true,
      let session = try request.target.ref.flatMap(sessionState)
    else { return }
    func note(_ session: String, work: UUID?) throws {
      let mark = Mark.stopped(session, work: work)
      if done, try db.first("SELECT 1 FROM marks WHERE id = ?", [mark.id], { _ in true }) == true { return }
      try putMark(mark, at: choosing(session))
    }
    try note(session.sessionID, work: session.turnOpener?.delivery)
    // 它叫来的帮手随它停下（`cutCalls`），也是他叫停的
    for call in try placedCalls(by: session.sessionID) where call.isRunning { if let helper = call.helper { try note(helper.sessionID, work: call.id) } }
  }

  /// 点名结束作废排在它前面、还没执行的话；随任务休眠不作废任何话（有话在路上时宿主不请它）。
  private static let endedLater = """
    r.mode IN (\(sqlList(DeliveryMode.requiresReadySession.sorted { $0.rawValue < $1.rawValue }))) AND
      EXISTS (SELECT 1 FROM deliveryRequests AS e WHERE e.hostID = r.hostID AND e.targetKind = r.targetKind
        AND e.targetRef = r.targetRef AND \(DeliveryRequest.explicitEndSQL("e")) AND e.status <> '\(DeliveryStatus.failed.rawValue)' AND e.rowid > r.rowid)
    """

  private static let abandonedDelivery = """
    (\(endedLater)) OR EXISTS (SELECT 1 FROM deliveryRequests AS c WHERE c.mode = 'withdraw' AND c.content = r.id)
    """

  /// 过了时候、不再派发的：指令与接手了没准备好的到点就算；他说的话晚到时，后面已有新的话送到那条会话（或那张卡又交出去过）才算。
  private static func overdueDelivery(at now: String) -> String {
    """
    r.mode NOT IN (\(sqlList(DeliveryMode.timeless.sorted { $0.rawValue < $1.rawValue }))) AND \(DeliveryRequest.lateAtSQL("r")) <= \(now) AND (r.status <> '\(DeliveryStatus.pending.rawValue)'
      OR r.mode NOT IN (\(sqlList(DeliveryMode.spoken.sorted { $0.rawValue < $1.rawValue })))
      OR EXISTS (SELECT 1 FROM sendRecords AS s WHERE s.targetRef = r.targetRef AND s.sentAt > r.createdAt)
      OR (r.mode = '\(DeliveryMode.start.rawValue)' AND r.cardID IS NOT NULL AND NOT \(latestHandoff("r"))))
    """
  }

  func isDeliveryOverdue(_ id: UUID) throws -> Bool {
    try db.first("SELECT 1 FROM deliveryRequests AS r WHERE r.id = ?1 AND \(Self.overdueDelivery(at: "?2"))", [id, timing.now()]) { _ in true } ?? false
  }

  public func isDeliveryAbandoned(_ id: UUID) throws -> Bool {
    try db.first("SELECT 1 FROM deliveryRequests AS r WHERE r.id = ? AND (\(Self.abandonedDelivery))", [id]) { _ in true } ?? false
  }

  func abandonPreparedDeliveries(for host: String) throws {
    try write {
      let predicate = "r.hostID = ?1 AND r.status IN (\(DeliveryStatus.waitingSQL)) AND (\(Self.endedLater))"
      try db.run("""
        UPDATE deliveryRequests AS r SET status = 'not_delivered', failure = ?2, completedAt = ?3,
          modifiedAt = MAX(modifiedAt + 1, ?3) WHERE \(predicate)
        """, [host, DeliveryPreparation.abandoned.stored, stamp])
    }
  }

  public func mayBeginDelivery(_ id: UUID) throws -> Bool {
    try db.first("""
      SELECT 1 FROM deliveryRequests AS r WHERE r.id = ? AND r.status = 'executing' AND r.deadlineAt > ?
        AND NOT (\(Self.endedLater))
      """, [id, timing.now()]) { _ in true } ?? false
  }

  func awaitDeliveryTarget(_ request: DeliveryRequest, reason: ShownText) throws -> DeliveryRequest? {
    try write {
      try db.run(
        """
        UPDATE deliveryRequests AS r SET status = 'preparing', failure = ?, deadlineAt = COALESCE(deadlineAt, ?), modifiedAt = MAX(modifiedAt + 1, ?)
        WHERE id = ? AND status = ? AND status IN (\(DeliveryStatus.waitingSQL))
        """, [reason.stored, timing.now().addingTimeInterval(DeliveryRequest.phaseLimit), stamp, request.id, request.status.rawValue])
      guard db.changes > 0, let current = try find(DeliveryRequest.self, request.id) else { return nil }
      if let due = current.dispatchDeadline, timing.now() >= due {
        try applyDeliveryOutcome(current, .failed(current.expiry), at: timing.now())
      }
      return try find(DeliveryRequest.self, request.id)
    }
  }

  func deliveryTargetReady(_ id: UUID) throws {
    try write {
      try db.run("""
        UPDATE deliveryRequests SET failure = ?, modifiedAt = MAX(modifiedAt + 1, ?) WHERE id = ? AND status = 'preparing'
        """, [DeliveryPreparation.ready.stored, stamp, id])
    }
  }

  func expiredUnclaimedDeliveries(for host: String) throws -> [DeliveryRequest] {
    let now = timing.now()
    return try pendingDeliveries(for: host).filter { request in
      guard let due = request.lateAt else { return false }
      guard due > now else { return try isDeliveryOverdue(request.id) }
      expire(at: due)
      return false
    }
  }

  func unsettledDeliveries(for host: String) throws -> [DeliveryRequest] {
    try select(DeliveryRequest.self, where: "hostID = ? AND status IN (\(DeliveryStatus.claimedSQL))", [host])
  }

}
