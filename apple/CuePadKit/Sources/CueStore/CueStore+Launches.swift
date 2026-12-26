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
      if launch.prompt?.allSatisfy(\.isWhitespace) != false { launch.prompt = earlier?.launch?.prompt }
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
      try noteOpened(session.sessionID, by: request)
    }
  }
}
