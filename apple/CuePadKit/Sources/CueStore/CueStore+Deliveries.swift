import CueText
import Foundation

public enum SessionLaunchIntent: Sendable {
    case new
    case replacing(UUID)
    /// 确认过后再开一次：上一次（`UUID`）不知道开没开，留着它；这一次接着用它那件任务。
    case repeatingConfirmed(UUID)

    /// 这一次接着的上一次请求。
    public var earlier: UUID? {
        switch self {
        case .new: nil
        case .replacing(let id), .repeatingConfirmed(let id): id
        }
    }
}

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
      if let existing = try select(DeliveryRequest.self, where: "mode = 'withdraw' AND content = ? AND status IN (\(DeliveryStatus.openSQL))", [id.uuidString.lowercased()]).first {
        return existing
      }
      return try insertDelivery(id.uuidString.lowercased(), to: original.target, on: original.hostID, mode: .withdraw, origin: nil)
    }
  }

  func insertDelivery(
    _ content: String, to target: SendTarget, on host: String, mode: DeliveryMode, card: UUID? = nil, origin: DeliveryOrigin?, id: UUID = UUID()
  ) throws -> DeliveryRequest {
    guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CueStoreError.blankDeliveryContent }
    // 对会话说的话带的卡已不在（删了、清了）就当没带："重发"先撤回没送到的那句，为它建的空任务随之删掉，新的一句照旧带着那张卡的编号。
    // 撤回不在此列：删卡时撤开会话请求的那条撤回带的正是刚删的这张（`settleWithdrawal`）
    var card = DeliveryMode.spoken.contains(mode) ? try card.flatMap { id in try find(Card.self, id).flatMap { $0.deletedAt == nil ? id : nil } } : card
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
    if card == nil, let session = target.ref, target.kind == .known(.piSession), DeliveryMode.spoken.contains(mode) {
      // 只记他自己说的（没有来源）：Cue 的、别的会话问的不算他说过话，问一句不让一条事已交走的会话自成一件事（`departure`）
      if origin == nil { try putMark(.spokenTo(session), at: now) }
      if mode == .send || mode == .command { card = try taskForWaking(session, at: now) }
    }
    var request = DeliveryRequest(
      id: id, content: content, target: target, hostID: host, mode: .known(mode), cardID: card,
      status: .known(.pending), reason: nil, handledBy: nil, createdAt: now, completedAt: nil, modifiedAt: now,
      resultReceivedAt: nil, origin: origin.map(Open.known))
    if let card, mode == .start || mode == .send || mode == .command {
      let leaf = try link(of: card)?.isTask == true ? homeLeaf(card) : card
      request.cardID = leaf
      request.sessionBindingRevision = try reviseSessionBinding(leaf, explicit: false)
    }
    try reopenTasks(spokenBy: request)
    if let leaf = request.cardID, mode == .start || mode == .send || mode == .command { try beginTask(leaf, at: now) }
    try noteHanded(by: request)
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

  /// 开新会话。接着上一次（`intent`）的就是重试那一条：同一件任务，这次没给要说的话时沿用那一句；换下的那一条（`replacing`）随之撤掉。
  public func requestLaunch(
    _ launch: LaunchRequest, title: String, on host: String, card: UUID? = nil, cue: Bool = false, intent: SessionLaunchIntent = .new
  ) throws -> DeliveryRequest {
    try write {
      let earlier = try intent.earlier.flatMap(deliveryRequest)
      let owner = card ?? earlier?.cardID
      if case .repeatingConfirmed = intent {} else if let owner, try unresolvedLaunches(for: owner).contains(where: { $0.id != intent.earlier }) {
        throw CueStoreError.deliveryAlreadyHanded
      }
      let card = try owner ?? insertEmptyTask(in: launch.project).id
      var launch = launch
      if launch.prompt?.isEmpty != false { launch.prompt = earlier?.launch?.prompt }
      launch.name = try sessionName(forCard: card)
      if try link(of: card)?.isTask == true { launch.createdForTaskID = try homeLeaf(card) }
      let request = try insertDelivery(
        launch.stored, to: SendTarget(kind: .piSession, name: title, ref: nil), on: host, mode: .start, card: card, origin: cue ? .cue : nil)
      if case .replacing(let previous) = intent, try !removeFailedDelivery(previous), try !removeUnstartedDelivery(previous, locallyOn: nil) {
        throw CueStoreError.deliveryAlreadyHanded
      }
      return request
    }
  }

  public func unresolvedLaunches(for card: UUID) throws -> [DeliveryRequest] {
    try select(DeliveryRequest.self, where: "cardID = ? AND \(Self.unresolvedLaunch)", [card], orderBy: "createdAt DESC, rowid DESC")
  }

  /// 这些任务各自在路上的那条开新会话请求（最近一条）：会话开出来之前，没起名的事用它那句话当名字（`TaskName`）。
  public func pendingLaunches(of cards: [UUID]) throws -> [UUID: DeliveryRequest] {
    guard !cards.isEmpty else { return [:] }
    return try latestUnresolvedLaunches(where: "cardID IN (SELECT value FROM json_each(?))", [Self.idList(cards)])
  }

  public func latestUnresolvedLaunches() throws -> [UUID: DeliveryRequest] {
    try latestUnresolvedLaunches(where: "cardID IS NOT NULL", [])
  }

  private func latestUnresolvedLaunches(where clause: String, _ arguments: [any SQLBindable]) throws -> [UUID: DeliveryRequest] {
    let requests = try select(DeliveryRequest.self, where: "\(clause) AND \(Self.unresolvedLaunch)", arguments, orderBy: "createdAt DESC, rowid DESC")
    return Dictionary(requests.compactMap { request in request.cardID.map { ($0, request) } }, uniquingKeysWith: { newer, _ in newer })
  }

  /// 删掉任务卡时，为它开会话的请求还没被 Mac 领走的一并撤回，那句话写回卡上（撤销删除时还在）。这台撤不掉的（已传上去、不在这台执行）
  /// 发一条带着这张卡的撤回（`settleWithdrawal`）：Mac 先办撤回再领开会话的请求；撤回到时已被领走、会话已开出来的，随任务收尾（规则 A）。
  func withdrawUnclaimedLaunches(of card: UUID) throws {
    let launches = try select(
      DeliveryRequest.self, where: "cardID = ? AND mode = '\(DeliveryMode.start.rawValue)' AND status IN (\(DeliveryStatus.waitingSQL)) AND handledBy IS NULL",
      [card])
    for launch in launches {
      let removed = try removeUnstartedDelivery(launch.id, locallyOn: host)
      try revertLaunch(launch)
      let content = launch.id.uuidString.lowercased()
      guard !removed, try select(
        DeliveryRequest.self, where: "mode = '\(DeliveryMode.withdraw.rawValue)' AND content = ? AND status IN (\(DeliveryStatus.openSQL))", [content]
      ).isEmpty else { continue }
      _ = try insertDelivery(content, to: launch.target, on: launch.hostID, mode: .withdraw, card: card, origin: nil)
    }
  }

  /// 开会话的请求没开出会话（没开成、或删卡时撤回）：为它开的那件任务回到待办（撤掉这次开工记的开始时间），
  /// 它还空着就把那句话写进正文（附件引用照带）。之后它就是一件普通的待办：名字来自正文，点"开始"走普通的开始。
  /// 已挂上会话、或之后又开过工的（开始时间不再是这条请求的）不动。
  func revertLaunch(_ request: DeliveryRequest) throws {
    guard request.mode == .known(.start), let id = request.cardID, let card = try find(Card.self, id), card.isTask, card.piSessionID == nil,
      card.startedAt == request.createdAt else { return }
    let now = stamp
    if card.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let prompt = request.launch?.prompt, !prompt.isEmpty {
      try db.run("UPDATE cards SET body = ?, modifiedAt = ? WHERE id = ?", [prompt, now, id])
      try registerAttachments(in: prompt)
    }
    try db.run(
      "UPDATE cards SET startedAt = NULL, modifiedAt = ?1 WHERE id IN (SELECT value FROM json_each(?2)) AND startedAt = ?3 AND completedAt IS NULL",
      [now, Self.idList([id] + (try ancestors(of: id))), request.createdAt])
  }

  /// 宿主上，开会话没开成时那件任务还没同步到：卡到了再把它转回待办（`revertLaunch`）。
  func revertFailedLaunches(of cards: Set<UUID>) throws {
    guard let host, !cards.isEmpty else { return }
    let failed = try select(
      DeliveryRequest.self,
      where: "cardID IN (SELECT value FROM json_each(?)) AND mode = '\(DeliveryMode.start.rawValue)' AND status = '\(DeliveryStatus.failed.rawValue)' AND hostID = ?",
      [Self.idList(cards), host])
    for request in failed { try revertLaunch(request) }
  }


  private static let unresolvedLaunch =
    "mode = '\(DeliveryMode.start.rawValue)' AND status != '\(DeliveryStatus.failed.rawValue)' AND \(launchUnclaimed)"

  /// 为这张任务卡开的会话叫什么：它那件事（顶层任务）的名字（`TaskName`），没起名的不起。
  func sessionName(forCard card: UUID) throws -> String? {
    guard let card = try find(Card.self, card), card.isTask else { return nil }
    let top = card.parentID == nil ? card : try find(Card.self, try top(of: card.id)) ?? card
    let title = CueSummary.plainTitle(of: top.body)
    return title.isEmpty ? nil : CueName.clipped(title)
  }

  static let launchUnclaimed = "NOT EXISTS (SELECT 1 FROM piSessionStates s WHERE s.launchToken = \(launchToken("deliveryRequests")))"

  static func launchToken(_ alias: String) -> String {
    "CASE WHEN json_valid(\(alias).content) THEN json_extract(\(alias).content, '$.token') END"
  }

  /// 这条投送还是那张卡此刻的会话绑定：之后明说绑了别的或解了绑（`bindSession`、`unbindSession`）的，不再算这张卡交出去的会话。
  static func bindingCurrent(_ alias: String) -> String {
    "json_extract(\(alias).sessionBindingRevision, '$.id') IS (SELECT json_extract(sessionBindingRevision, '$.id') FROM cards WHERE id = \(alias).cardID)"
  }

  static func latestHandoff(_ alias: String) -> String {
    "\(alias).createdAt = (SELECT MAX(q.createdAt) FROM deliveryRequests q WHERE q.cardID = \(alias).cardID)"
  }

  func claimLaunchedCards() throws {
    let requests = try select(DeliveryRequest.self, where: """
      mode = 'start' AND EXISTS (
        SELECT 1 FROM piSessionStates s LEFT JOIN cards c ON c.id = deliveryRequests.cardID
        WHERE s.launchToken = \(Self.launchToken("deliveryRequests")) AND (
          (s.createdForTaskID IS NULL AND json_extract(deliveryRequests.content, '$.createdForTaskID') IS NOT NULL)
          OR (json_extract(c.sessionBindingRevision, '$.id') = json_extract(deliveryRequests.sessionBindingRevision, '$.id') AND c.piSessionID IS NOT s.sessionID)))
      """)
    for request in requests {
      guard let launch = request.launch,
        let session = try select(SessionState.self, where: "launchToken = ?", [launch.token]).first else { continue }
      try recordSessionCreationInTransaction(session.sessionID, from: request)
      try linkDeliveredCardInTransaction(request, toSession: session.sessionID)
    }
  }

  public func requestBind(_ bind: BindRequest, title: String, on host: String) throws -> DeliveryRequest {
    try requestDelivery(bind.stored, to: SendTarget(kind: .mac, name: title, ref: nil), on: host, mode: .bind)
  }

  public func requestTidy(_ orders: [TidyOrder], on host: String) throws -> DeliveryRequest {
    try requestDelivery(JSONColumn.encode(orders), to: SendTarget(kind: .mac, name: String(localized: "技能与规则"), ref: nil), on: host, mode: .tidy)
  }

  public func requestLibraryEdit(_ edit: LibraryEdit, title: String, on host: String) throws -> DeliveryRequest {
    try requestDelivery(edit.stored, to: SendTarget(kind: .mac, name: title, ref: nil), on: host, mode: .libraryEdit)
  }

  public func deliveryRequests() throws -> [DeliveryRequest] {
    let requests = try select(DeliveryRequest.self, orderBy: "createdAt DESC, rowid DESC")
    let now = timing.now()
    for request in requests {
      if let due = Speech.deadline(request), due > now { expire(at: due) }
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

  public func withdrawFailedDelivery(_ id: UUID) throws -> Bool {
    try write { try removeFailedDelivery(id, withdrawn: true) }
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
      RETURNING cardID, CASE WHEN mode IN ('\(DeliveryMode.send.rawValue)', '\(DeliveryMode.command.rawValue)') THEN targetRef END,
        CASE WHEN status != '\(DeliveryStatus.succeeded.rawValue)' AND mode IN ('\(DeliveryMode.start.rawValue)', '\(DeliveryMode.send.rawValue)') THEN id END
      """, arguments
    ) { (card: $0.uuidOrNil(0), waking: $0.textOrNil(1), unheard: $0.uuidOrNil(2)) }
    for (card, waking, unheard) in removed {
      guard let card else { continue }
      if let unheard { try putMark(.unheard(unheard), at: stamp) }
      if withdrawn { try discardUnusedEmptyTask(card, waking: waking) }
    }
    return !removed.isEmpty
  }
}
