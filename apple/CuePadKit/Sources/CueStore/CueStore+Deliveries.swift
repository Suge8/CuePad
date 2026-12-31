import Foundation

extension CueStore {
  @discardableResult
  public func requestDelivery(
    _ content: String, to target: SendTarget, on host: String, mode: DeliveryMode = .send, card: UUID? = nil, cue: Bool = false, id: UUID = UUID()
  ) throws -> DeliveryRequest {
    try write { try insertDelivery(content, to: target, on: host, mode: mode, card: card, origin: cue ? .cue : nil, id: id) }
  }

  public func requestDeliveryWithdrawal(_ id: UUID) throws -> DeliveryRequest? {
    try write {
      guard let original = try find(DeliveryRequest.self, id), original.status == .known(.preparing) else { return nil }
      return try insertWithdrawal(of: original)
    }
  }

  private func insertWithdrawal(of original: DeliveryRequest) throws -> DeliveryRequest {
    let id = original.id.uuidString.lowercased()
    if let existing = try select(DeliveryRequest.self, where: "mode = 'withdraw' AND content = ? AND status IN (\(DeliveryStatus.openSQL))", [id]).first { return existing }
    return try insertDelivery(id, to: original.target, on: original.hostID, mode: .withdraw, origin: nil)
  }

  func insertDelivery(
    _ content: String, to target: SendTarget, on host: String, mode: DeliveryMode, card: UUID? = nil, origin: DeliveryOrigin?, id: UUID = UUID()
  ) throws -> DeliveryRequest {
    guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CueStoreError.blankDeliveryContent }
    // 对会话说的话带的卡已不在（删了、清了）就当没带："重发"先撤回没送到的那句，为它建的空任务随之删掉，新的一句照旧带着那张卡的编号。
    // 撤回不在此列：删卡时撤开会话请求的那条撤回带的正是刚删的这张（`settleWithdrawal`）
    var card = DeliveryMode.occupying.contains(mode) ? try card.flatMap { id in try find(Card.self, id).flatMap { $0.deletedAt == nil ? id : nil } } : card
    if let session = target.ref, target.kind == .known(.piSession), DeliveryMode.requiresReadySession.contains(mode) {
      try requireSessionAvailable(session)
      if let card, try link(of: card)?.isTask == true { try requireSessionFree(session, for: card) }
    }
    if mode == .answer, let session = target.ref {
      let answer = Answer(stored: content)
      _ = try stillAsked(answer?.promptID, in: sessionTarget(session, name: target.name).state)
      // 手快连按两下：头一条还在路上，第二下得到的还是它
      if let answer, let given = try deliveryRequests(toSession: session).last(where: { $0.answer == answer && $0.origin == origin.map(Open.known) }),
        Speech.trip(given, at: .always(at: timing.now())).awaitingResult { return given }
    }
    let now = stamp
    if origin == .cue, mode == .send, let session = target.ref, target.kind == .known(.piSession) { try putLeft([], removing: [session]) }
    if card == nil, let session = target.ref, target.kind == .known(.piSession), DeliveryMode.toSession.contains(mode) {
      // 只记他自己说的（没有来源）：Cue 的话不让一条事已交走的会话自成一件事（`departure`）
      if origin == nil { try putMark(.spokenTo(session), at: now) }
      if mode == .send { card = try taskForWaking(session, at: now) }
    }
    var request = DeliveryRequest(
      id: id, content: content, target: target, hostID: host, mode: .known(mode), cardID: card,
      status: .known(.pending), reason: nil, handledBy: nil, createdAt: now, completedAt: nil, modifiedAt: now,
      resultReceivedAt: nil, origin: origin.map(Open.known))
    if let card, mode == .start || mode == .send || mode == .command {
      let leaf = try link(of: card)?.isTask == true ? homeLeaf(card) : card
      request.cardID = leaf
      request.sessionBindingRevision = try reviseSessionBinding(leaf, explicit: false)
      request.sessionBindingRevision?.handed = try find(Card.self, leaf)?.version(leading: content)
    }
    try reopenTasks(spokenBy: request)
    if let leaf = request.cardID, mode == .start || mode == .send || mode == .command { try beginTask(leaf, at: now) }
    try insert(request)
    for key in Set(request.attachmentKeys) { try registerAttachment(key) }
    return request
  }

  public func requestAnswer(_ answer: Answer, to target: SendTarget, on host: String, cue: Bool = false) throws -> DeliveryRequest {
    try requestDelivery(answer.stored, to: target, on: host, mode: .answer, cue: cue)
  }

  public func requestConfig(_ config: SessionConfig, to target: SendTarget, on host: String) throws -> DeliveryRequest {
    try requestDelivery(config.stored, to: target, on: host, mode: .config)
  }

  public func requestEnd(of target: SendTarget, on host: String, cue: Bool = false) throws -> DeliveryRequest {
    try write { try requestControl(.end, of: target, on: host, cue: cue, content: DeliveryRequest.EndKind.explicit.stored) }
  }

  public func requestStop(of target: SendTarget, on host: String, cue: Bool = false) throws -> DeliveryRequest {
    try write { try requestControl(.stop, of: target, on: host, cue: cue) }
  }

  public func requestRetry(of target: SendTarget, on host: String) throws -> DeliveryRequest {
    try write { try requestControl(.retry, of: target, on: host, cue: false) }
  }

  func requestControl(_ mode: DeliveryMode, of target: SendTarget, on host: String, cue: Bool, content: String? = nil) throws -> DeliveryRequest {
    let content = content ?? mode.rawValue
    if let ref = target.ref, let open = try deliveryRequests(toSession: ref).last(where: { $0.mode == .known(mode) && $0.content == content && Speech.trip($0, at: .always(at: timing.now())).awaitingResult }) {
      return open
    }
    return try insertDelivery(content, to: target, on: host, mode: mode, origin: cue ? .cue : nil)
  }

  public func requestBind(_ bind: BindRequest, title: String, on host: String) throws -> DeliveryRequest {
    try requestDelivery(bind.stored, to: SendTarget(kind: .mac, name: title, ref: nil), on: host, mode: .bind)
  }

  public func requestTidy(_ orders: [TidyOrder], on host: String) throws -> DeliveryRequest {
    try requestDelivery(JSONColumn.encode(orders), to: SendTarget(kind: .mac, name: String(localized: "技能与规则"), ref: nil), on: host, mode: .tidy)
  }

  /// 同一份字已经在路上的，就是那一次：App 重开后接着等也走这里。
  public func requestLibraryEdit(_ edit: LibraryEdit, title: String, on host: String) throws -> DeliveryRequest {
    try write {
      if let going = try openLibraryEdits(of: edit.file, on: host).last, going.libraryEdit?.text == edit.text { return going }
      return try insertDelivery(edit.stored, to: SendTarget(kind: .mac, name: title, ref: nil), on: host, mode: .libraryEdit, origin: nil)
    }
  }

  /// 发过的改动又不要了：还没传出去的当场删，传出去的请那台 Mac 别写；它正在写的就写了，随后照文件送来。
  public func withdrawLibraryEdits(of file: LibraryFile, on host: String) throws {
    try write {
      for edit in try openLibraryEdits(of: file, on: host) where try !removeUnstartedDelivery(edit.id, locallyOn: nil) { _ = try insertWithdrawal(of: edit) }
    }
  }

  private func openLibraryEdits(of file: LibraryFile, on host: String) throws -> [DeliveryRequest] {
    try select(
      DeliveryRequest.self, where: "mode = '\(DeliveryMode.libraryEdit.rawValue)' AND hostID = ? AND status IN (\(DeliveryStatus.openSQL))", [host], orderBy: "createdAt, rowid"
    ).filter { try $0.libraryEdit?.file == file && !isDeliveryAbandoned($0.id) }
  }

  /// 这条投送还是那张卡此刻的会话绑定：之后明说绑了别的或解了绑（`bindSession`、`unbindSession`）的，不再算这张卡交出去的会话。
  static func bindingCurrent(_ alias: String) -> String {
    "json_extract(\(alias).sessionBindingRevision, '$.id') IS (SELECT json_extract(sessionBindingRevision, '$.id') FROM cards WHERE id = \(alias).cardID)"
  }

  static func latestHandoff(_ alias: String) -> String {
    "\(alias).createdAt = (SELECT MAX(q.createdAt) FROM deliveryRequests q WHERE q.cardID = \(alias).cardID)"
  }

  public func deliveryRequests() throws -> [DeliveryRequest] {
    let requests = try select(DeliveryRequest.self, orderBy: "createdAt DESC, rowid DESC")
    let now = timing.now()
    for request in requests {
      if let due = Speech.lapse(request), due > now { expire(at: due) }
    }
    return requests
  }

  public func deliveryRequest(_ id: UUID) throws -> DeliveryRequest? { try find(DeliveryRequest.self, id) }

  public func cueRequests(_ modes: Set<DeliveryMode>) throws -> [DeliveryRequest] {
    try select(
      DeliveryRequest.self, where: "origin = '\(DeliveryOrigin.cue.rawValue)' AND mode IN (\(sqlList(modes)))", orderBy: "createdAt, rowid")
  }

  public func cueOpenedSessions() throws -> [CueOpenedSession] {
    try db.query(
      """
      SELECT s.sessionID, r.cardID, s.createdAt FROM deliveryRequests r
        JOIN piSessionStates s ON s.launchToken = \(Self.launchToken("r"))
      WHERE r.origin = '\(DeliveryOrigin.cue.rawValue)' AND r.mode = '\(DeliveryMode.start.rawValue)'
      ORDER BY s.createdAt
      """
    ) { CueOpenedSession(session: $0.text(0), card: $0.uuidOrNil(1), at: $0.date(2)) }
  }

  public nonisolated func outcome(of request: DeliveryRequest) async throws -> DeliveryRequest {
    for try await current in observe({ try $0.latest(of: request) }) {
      guard let current else { throw CueStoreError.notFound }
      if !current.isOpen { return current }
    }
    throw CancellationError()
  }

  /// 等到它有结论；途中知道那台 Mac 不在（刚回到前台才拉到的、等着时睡了的）就不等，交回 nil。
  public nonisolated func outcome(of request: DeliveryRequest, whileOnline host: String) async throws -> DeliveryRequest? {
    let answered = observe { store in
      guard let current = try store.latest(of: request) else { throw CueStoreError.notFound }
      return try !current.isOpen || !store.macOnline(host) ? current : nil
    }
    for try await current in answered { if let current { return current.isOpen ? nil : current } }
    throw CancellationError()
  }

  public func latest(of request: DeliveryRequest) throws -> DeliveryRequest? {
    if var current = try deliveryRequest(request.id) {
      guard current.isOpen else { return current }
      let moment = Speech.Moment.always(at: timing.now())
      switch Speech.trip(current, at: moment) {
      case .unconfirmed:
        current.status = .known(.unconfirmed)
        current.reason = Speech.unconfirmedReason
      default:
        if let due = Speech.deadline(current) { expire(at: due) }
      }
      return current
    }
    guard try db.first("SELECT 1 FROM piMessages WHERE deliveryID = ?", [request.id], { _ in true }) != nil else { return nil }
    var arrived = request
    arrived.status = .known(.succeeded)
    return arrived
  }

  public func deliveryRequests(toSession sessionID: String) throws -> [DeliveryRequest] {
    try select(
      DeliveryRequest.self, where: "targetKind = '\(SendTargetKind.piSession.rawValue)' AND targetRef = ?", [sessionID],
      orderBy: "createdAt, rowid")
  }

  /// 收走没送到的一条，或对会话说的、说不准送到没有的一句，交回是不是这一次收走的：重发先收走再写新的，连点两下第二下收不到、不会再发。
  public func withdrawFailedDelivery(_ id: UUID) throws -> Bool {
    try write { try removeDeliveries(where: "id = ? AND (status = '\(DeliveryStatus.failed.rawValue)' OR (status = '\(DeliveryStatus.unconfirmed.rawValue)' AND mode = '\(DeliveryMode.send.rawValue)'))", [id], withdrawn: true) }
  }

  func removeFailedDelivery(_ id: UUID, withdrawn: Bool = false) throws -> Bool {
    try removeDeliveries(where: "id = ? AND status = '\(DeliveryStatus.failed.rawValue)'", [id], withdrawn: withdrawn)
  }

  public func deleteDelivery(_ id: UUID) throws {
    try write { _ = try removeDeliveries(where: "id = ?", [id], withdrawn: true) }
  }

  public func withdrawDelivery(_ id: UUID, locallyOn host: String? = nil) throws -> Bool {
    try write { try removeUnstartedDelivery(id, locallyOn: host, withdrawn: true) }
  }

  func removeUnstartedDelivery(_ id: UUID, locallyOn host: String?, withdrawn: Bool = false) throws -> Bool {
    try removeDeliveries(
      where: """
        id = ?1 AND status IN (\(DeliveryStatus.waitingSQL)) AND handledBy IS NULL
          AND (hostID = ?2 OR NOT EXISTS (
            SELECT 1 FROM syncRecords WHERE recordName = ?1 AND (sentDigests IS NOT NULL OR pushedModifiedAt IS NOT NULL)))
        """, [id, host], withdrawn: withdrawn)
  }

  /// 删投送请求，交回删没删。`withdrawn`：是他撤回或划掉的；为它建的空任务（开新会话的、对没有任务的已结束会话说话的）没用上就一起删
  /// （`discardUnusedEmptyTask`）。重试换下旧的、过期清掉、删卡时撤回的不删任务。
  func removeDeliveries(where clause: String, _ arguments: [any SQLBindable], withdrawn: Bool = false) throws -> Bool {
    let removed = try db.query(
      """
      DELETE FROM deliveryRequests WHERE \(clause)
      RETURNING cardID, CASE WHEN mode IN ('\(DeliveryMode.send.rawValue)', '\(DeliveryMode.command.rawValue)') THEN targetRef END
      """, arguments
    ) { (card: $0.uuidOrNil(0), waking: $0.textOrNil(1)) }
    if withdrawn {
      for (card, waking) in removed { if let card { try discardUnusedEmptyTask(card, waking: waking) } }
    }
    return !removed.isEmpty
  }
}
