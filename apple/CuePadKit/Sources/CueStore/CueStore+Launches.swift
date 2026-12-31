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
  /// 开新会话：说的是那张卡此刻的正文，加上他这次另外说的（`LaunchRequest.said`）。
  /// 接着上一次（`intent`）的是再开一次：不带卡的接着用上一次为那句话建的任务；换下的那一条（`replacing`）随之撤掉。
  public func requestLaunch(
    _ launch: LaunchRequest, title: String, on host: String, card: UUID? = nil, cue: Bool = false, intent: SessionLaunchIntent = .new, id: UUID = UUID()
  ) throws -> DeliveryRequest {
    try write {
      let earlier = try intent.earlier.flatMap(deliveryRequest)
      let owner = try card ?? earlier.flatMap(taskMade)
      if case .repeatingConfirmed = intent {} else if let owner, try unresolvedLaunches(for: owner).contains(where: { $0.id != intent.earlier }) {
        throw CueStoreError.deliveryAlreadyHanded
      }
      let card = try owner ?? insertEmptyTask(in: launch.project).id
      var launch = launch
      if try link(of: card)?.isTask == true { launch.createdForTaskID = try homeLeaf(card) }
      let leaf = launch.createdForTaskID ?? card
      if launch.said.allSatisfy(\.isWhitespace) { launch.said = "" }
      if let earlier, earlier.cardID == leaf {
        launch.said = try sayingAgain(launch.said, after: earlier)
        try clearStart(of: earlier)
      } else if let earlier {
        try revertHandoff(earlier)
      }
      launch.name = try sessionName(forCard: card)
      let parts = [try opening(of: leaf, true), launch.said].filter { !$0.isEmpty }
      launch.prompt = parts.isEmpty ? nil : parts.joined(separator: "\n\n")
      let request = try insertDelivery(
        launch.stored, to: SendTarget(kind: .piSession, name: title, ref: nil), on: host, mode: .start, card: card, origin: cue ? .cue : nil, id: id)
      if case .replacing(let previous) = intent, try !removeFailedDelivery(previous), try !removeUnstartedDelivery(previous, locallyOn: nil) {
        throw CueStoreError.deliveryAlreadyHanded
      }
      return request
    }
  }

  /// 上一次为那句话建的任务，还没人动过：正文空着或就是那句，没加步骤，没挂上会话。
  private func taskMade(for earlier: DeliveryRequest) throws -> UUID? {
    guard let launch = earlier.launch, launch.said == launch.prompt ?? "" else { return nil }
    return try db.first(
      "SELECT id FROM cards WHERE id = ? AND body IN ('', ?) AND piSessionID IS NULL AND \(Self.taskOpen) AND \(Self.isLeaf("cards"))",
      [earlier.cardID, launch.said]) { $0.uuid(0) }
  }

  /// 同一件任务再开一次，他另外说的那句：这次说了就用这次的，上一次没开成时写到任务上的那句换下；这次没说、任务也空着，就还是上一次那句。
  private func sayingAgain(_ said: String, after earlier: DeliveryRequest) throws -> String {
    guard let id = earlier.cardID, let task = try find(Card.self, id), let before = earlier.launch?.said, !before.isEmpty else { return said }
    if said.isEmpty { return task.handout.isEmpty ? before : "" }
    if earlier.status == .known(.failed), task.body == before {
      try db.run("UPDATE cards SET body = '', modifiedAt = ? WHERE id = ?", [stamp, id])
    }
    return said
  }

  /// 他把写到任务上的那句删了或改了：以卡上的为准，请求里的那份不再说。
  func dropSaid(of task: UUID, from old: String, to new: String) throws {
    for request in try select(
      DeliveryRequest.self, where: "cardID = ? AND mode = '\(DeliveryMode.start.rawValue)' AND status != '\(DeliveryStatus.succeeded.rawValue)'", [task]) {
      guard var launch = request.launch, !launch.said.isEmpty, old.contains(launch.said), !new.contains(launch.said) else { continue }
      launch.said = ""
      try db.run("UPDATE deliveryRequests SET content = ?, modifiedAt = MAX(modifiedAt + 1, ?) WHERE id = ?", [launch.stored, stamp, request.id])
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

  /// 开出这条会话的那次请求，头一句还没落进对话：同别的还没读到的话一样摆着。只问头一轮还没答完、对话空着的：早先的对话清掉了的不算。
  public func opening(of session: SessionState) throws -> DeliveryRequest? {
    guard let token = session.launchToken, session.lastPrompt == nil else { return nil }
    return try select(
      DeliveryRequest.self, where: "mode = '\(DeliveryMode.start.rawValue)' AND \(Self.launchToken("deliveryRequests")) = ?", [token], limit: 1
    ).first { $0.launch?.prompt?.isEmpty == false }
  }

  /// 删掉任务卡时，为它开会话的请求还没被 Mac 领走的一并撤回，那句话写回卡上（撤销删除时还在）。这台撤不掉的（已传上去、不在这台执行）
  /// 发一条带着这张卡的撤回（`settleWithdrawal`）：Mac 先办撤回再领开会话的请求；撤回到时已被领走、会话已开出来的，随任务收尾（规则 A）。
  func withdrawUnclaimedLaunches(of card: UUID) throws {
    let launches = try select(
      DeliveryRequest.self, where: "cardID = ? AND mode = '\(DeliveryMode.start.rawValue)' AND status IN (\(DeliveryStatus.waitingSQL)) AND handledBy IS NULL",
      [card])
    for launch in launches {
      let removed = try removeUnstartedDelivery(launch.id, locallyOn: host)
      try revertHandoff(launch)
      let content = launch.id.uuidString.lowercased()
      guard !removed, try select(
        DeliveryRequest.self, where: "mode = '\(DeliveryMode.withdraw.rawValue)' AND content = ? AND status IN (\(DeliveryStatus.openSQL))", [content]
      ).isEmpty else { continue }
      _ = try insertDelivery(content, to: launch.target, on: launch.hostID, mode: .withdraw, card: card, origin: nil)
    }
  }

  /// 交出去却没交到（会话没开成、话没送到，或删卡时撤回）：还没有会话的那件任务回到待办。开会话的，任务还空着就把他另外说的那句写进正文（附件引用照带）。
  /// 之后它就是一件普通的待办：名字来自正文，点"开始"走普通的开始。已挂上会话的不动；之后又开过一次的，说的以那一次为准。
  func revertHandoff(_ request: DeliveryRequest) throws {
    guard let id = request.cardID, let card = try find(Card.self, id), card.isTask, card.piSessionID == nil else { return }
    let openedSince = try db.first(
      "SELECT 1 FROM deliveryRequests WHERE cardID = ? AND mode = '\(DeliveryMode.start.rawValue)' AND createdAt > ?", [id, request.createdAt]) { _ in true } ?? false
    if request.mode == .known(.start), card.handout.isEmpty, !openedSince, let said = request.launch?.said, !said.isEmpty {
      try db.run("UPDATE cards SET body = ?, modifiedAt = ? WHERE id = ?", [said, stamp, id])
      try registerAttachments(in: said)
    }
    try clearStart(of: request)
  }

  /// 撤掉这条请求开工时记的开始时间；之后又开过工的（开始时间不再是这条请求的）不动。
  private func clearStart(of request: DeliveryRequest) throws {
    guard let id = request.cardID else { return }
    try db.run(
      "UPDATE cards SET startedAt = NULL, modifiedAt = ?1 WHERE id IN (SELECT value FROM json_each(?2)) AND startedAt = ?3 AND completedAt IS NULL",
      [stamp, Self.idList([id] + (try ancestors(of: id))), request.createdAt])
  }

  /// 宿主上，开会话没开成时那件任务还没同步到：卡到了再把它转回待办（`revertHandoff`）。开始时间不再是那条请求的，就已经收过场了。
  func revertFailedLaunches(of cards: Set<UUID>) throws {
    guard let host, !cards.isEmpty else { return }
    let failed = try select(
      DeliveryRequest.self,
      where: """
        cardID IN (SELECT value FROM json_each(?)) AND mode = '\(DeliveryMode.start.rawValue)' AND status = '\(DeliveryStatus.failed.rawValue)' AND hostID = ?
          AND createdAt = (SELECT startedAt FROM cards WHERE id = cardID)
        """, [Self.idList(cards), host])
    for request in failed { try revertHandoff(request) }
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
          OR (s.calledBy IS NULL AND deliveryRequests.origin LIKE \(DeliveryOrigin.calledSQL))
          OR (json_extract(c.sessionBindingRevision, '$.id') = json_extract(deliveryRequests.sessionBindingRevision, '$.id') AND c.piSessionID IS NOT s.sessionID)))
      """)
    for request in requests {
      guard let launch = request.launch,
        let session = try select(SessionState.self, where: "launchToken = ?", [launch.token]).first else { continue }
      try recordSessionCreationInTransaction(session.sessionID, from: request)
      try linkDeliveredCardInTransaction(request, toSession: session.sessionID)
      try noteTaken(by: session.sessionID, from: request)
    }
  }
}
