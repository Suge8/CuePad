import Foundation

extension DeliveryRequest {
  func progress(after outcome: DeliveryOutcome, at completed: Date, resuming: Bool = false) -> (DeliveryStatus, ShownText?, Date?) {
    let (status, reason): (DeliveryStatus, ShownText?) =
      switch outcome {
      case .succeeded, .fetched: (.succeeded, nil)
      case .confirming where !resuming && deadlineAt.map({ completed < $0 }) != true:
        (.unconfirmed, Speech.unconfirmedReason)
      case .confirming: (.confirming, nil)
      case .failed(let reason): (.failed, reason)
      case .unconfirmed(let reason): (.unconfirmed, reason)
      }
    let deadline = status == .confirming && !resuming ? completed.addingTimeInterval(Self.phaseLimit) : deadlineAt
    return (status, reason, deadline)
  }

  static func mergingProgress(local: SyncRow, remote: SyncRow) -> SyncRow? {
    func progress(_ row: SyncRow) -> Int {
      switch row.text("status").flatMap(DeliveryStatus.init(rawValue:)) {
      case .succeeded: 6
      // 说不准的，那台 Mac 对过账后还会改判成没送到：同一级，以后写的为准
      case .unconfirmed, .failed: 4
      case .confirming: 3
      case .executing: 2
      case .preparing: 1
      case .pending: 0
      case nil: 5
      }
    }
    let localProgress = progress(local), remoteProgress = progress(remote)
    let samePhase = local.text("status") == remote.text("status")
    func deadline(_ row: SyncRow) -> Int64? {
      if case .int(let value) = row.fields["deadlineAt"] { value } else { nil }
    }
    let due = [deadline(local), deadline(remote)].compactMap { $0 }.min()
    let preservesDeadline = samePhase && due != deadline(remote)
    let preservesProgress = localProgress != remoteProgress && (localProgress > remoteProgress || local.modifiedAt > remote.modifiedAt)
    guard preservesDeadline || preservesProgress else { return nil }
    var repaired = local.modifiedAt > remote.modifiedAt ? local : remote
    let resolved = localProgress > remoteProgress ? local : remote
    for column in ["status", "failure", "handledBy", "completedAt", "deadlineAt"] { repaired.fields[column] = resolved.fields[column] }
    if samePhase { repaired.fields["deadlineAt"] = due.map(SQLValue.int) ?? .null }
    repaired.fields["modifiedAt"] = .int(max(local.modifiedAt, remote.modifiedAt) + 1)
    return repaired
  }
}

/// 会话记录里，对它说的一句怎么样了。
public enum DeliveryTrace: Sendable {
  case landed
  case absent
  /// 没有它，后来说的别的已经落进去了：会话按先后收话，它不会再落进去
  case passed
  /// 没有它，后来又说了一模一样的一句、送到了：他自己重发过
  case saidAgain
}

extension CueStore {
  public func trace(of request: DeliveryRequest, in session: String) throws -> DeliveryTrace {
    if try deliveryRequest(request.id)?.status == .known(.succeeded) { return .landed }
    if try db.first("SELECT 1 FROM piMessages WHERE deliveryID = ?", [request.id], { _ in true }) != nil { return .landed }
    let later = try db.query(
      """
      SELECT s.content FROM sendRecords s WHERE s.targetRef = ?1 AND s.sentAt > ?2 AND s.origin IS ?3
        AND EXISTS (SELECT 1 FROM piMessages m WHERE m.deliveryID = s.deliveryID)
      """,
      [session, request.createdAt, request.origin?.rawValue]) { $0.text(0) }
    let said = AgentNote.removed(from: request.launch?.prompt ?? request.content)
    return later.contains(said) ? .saidAgain : later.isEmpty ? .absent : .passed
  }

  func confirmDeliveries(among ids: Set<UUID>, session: String) throws {
    guard !ids.isEmpty else { return }
    try db.run("""
      UPDATE deliveryRequests SET status = 'succeeded', failure = NULL,
        completedAt = ?1, modifiedAt = MAX(modifiedAt + 1, ?1)
      WHERE status != 'succeeded' AND mode IN (\(DeliveryMode.landsAsMessageSQL)) AND id IN (SELECT value FROM json_each(?2))
        AND (targetRef = ?3 OR mode = 'start')
      """, [stamp, Self.idList(ids), session])
    try concludeLanded(ids, in: session)
    try reconcileDeliveredCards(deliveries: ids)
  }

  func applyIncomingDelivery(_ remote: SyncRow, systemFields: Data, serverAt: Date?, filling: Set<String>) throws {
    let awaitingResult = try isAwaitingResult(remote.id)
    try applyVersion(remote, systemFields, filling: filling)
    if let serverAt { try db.run("UPDATE deliveryRequests SET serverAt = ? WHERE id = ? AND serverAt IS NULL", [serverAt, remote.id]) }
    if awaitingResult {
      try db.run(
        "UPDATE deliveryRequests SET resultReceivedAt = ? WHERE id = ? AND status IN ('\(DeliveryStatus.succeeded.rawValue)', '\(DeliveryStatus.failed.rawValue)')",
        [stamp, remote.id])
    }
  }

  private func isAwaitingResult(_ id: String) throws -> Bool {
    try db.first(
      "SELECT 1 FROM deliveryRequests WHERE id = ? AND (status IN (\(DeliveryStatus.openSQL)) OR status = '\(DeliveryStatus.unconfirmed.rawValue)')", [id]) { _ in true } != nil
  }
}
