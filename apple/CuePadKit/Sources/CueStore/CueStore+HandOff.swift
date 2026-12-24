import CueText
import Foundation


extension CueStore {
  public func handOffPlan(_ task: UUID, host: String?, fresh: Bool = false, agent: AgentKind? = nil) throws -> HandOffPlan {
    let leaf = try workingLeaf(of: task)
    return HandOffPlan(
      leaf: leaf.id, destination: try destination(of: leaf, host: host, fresh: fresh, agent: agent), name: try sessionName(forCard: leaf.id))
  }

  private func destination(of leaf: Card, host: String?, fresh: Bool, agent: AgentKind?) throws -> HandOffPlan.Destination {
    if !fresh, let sessionID = leaf.piSessionID {
      let session = try sessionTarget(sessionID, name: try label(of: leaf))
      return .session(id: sessionID, title: session.target.name, host: session.host(or: host))
    }
    if !fresh, let session = try continuableSession(for: leaf.id, agent: agent) {
      return .session(id: session.sessionID, title: session.title, host: session.hostID)
    }
    guard let launchHost = try launchHost(for: leaf.projectID, preferring: host) else { throw CueStoreError.noMac }
    return .launch(project: leaf.projectID, host: launchHost)
  }

  public func startLeaf(
    _ leaf: UUID, agent: AgentKind? = nil, fresh: Bool = false, model: String? = nil, thinking: ThinkingLevel? = nil,
    host: String, cue: Bool = false, said: [String] = []
  ) throws -> DeliveryRequest {
    let plan = try handOffPlan(leaf, host: host, fresh: fresh, agent: agent)
    let card = try requireLeaf(plan.leaf)
    if !fresh, card.piSessionID != nil { throw CueStoreError.alreadyStarted(try label(of: card)) }
    let said = try handedOff(card) ? [] : said
    let content = (said + [try opening(of: plan.leaf, plan.opensSession)]).filter { !$0.isEmpty }.joined(separator: "\n\n")
    let handoffs = try handoffRequests(for: [plan.leaf])[plan.leaf] ?? []
    if handoffs.contains(where: { $0.mode == .known(.send) }) { throw CueStoreError.sending(try label(of: card)) }
    if handoffs.contains(where: { $0.mode == .known(.start) }) { throw CueStoreError.launching(try label(of: card)) }
    if cue, let step = try stepInHand(besides: card) { throw CueStoreError.stepInHand(try label(of: step)) }
    switch plan.destination {
    case .session(let sessionID, _, _):
      return try write { try say(content, to: try sessionTarget(sessionID, name: try label(of: card)), card: card.id, host: host, cue: cue) }
    case .launch(let project, let host):
      let kind = try launchAgent(agent, on: host)
      let key = try model.map { try cueModelKey($0, of: kind, host: host) }
      let launch = LaunchRequest(
        project: project, prompt: content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : content, token: UUID().uuidString,
        agent: kind, model: key, thinking: thinking)
      return try requestLaunch(launch, title: plan.name ?? "", on: host, card: card.id, cue: cue)
    }
  }

  /// 同一件任务里手上那一步：在跑、在等回答，或话正交过去。一件任务的步骤一步接一步，它停下之前 Cue 不开下一步：接着用它的会话会打断它，
  /// 另开一个会和它在同一个文件夹里改。你自己点开始的不拦。
  private func stepInHand(besides leaf: Card) throws -> Card? {
    guard let top = try find(Card.self, try topTask(of: leaf.id)), top.id != leaf.id else { return nil }
    let others = try leaves(of: top).filter { $0.id != leaf.id }, unfinished = others.filter { $0.completedAt == nil }
    let handing = try handoffRequests(for: unfinished.map(\.id))
    return try (unfinished + others.filter { $0.completedAt != nil }).first { try handing[$0.id] != nil || inHand($0, of: top) }
  }

  /// 做完的那一步也可能还没停：它的会话还在收尾，或又对它说了一句。它的会话已去做别的任务的，不算这一步的。
  private func inHand(_ step: Card, of top: Card) throws -> Bool {
    let requests = try select(
      DeliveryRequest.self, where: "cardID = ? AND mode IN ('\(DeliveryMode.start.rawValue)', '\(DeliveryMode.send.rawValue)')", [step.id])
    if requests.contains(where: \.isOpen) { return true }
    guard let id = step.piSessionID, let session = try sessionState(id), let state = session.state.known, !WorkState.closed.contains(state),
      try taskHolding(id, besides: top.id) == nil else { return false }
    if state.hasPendingWork {
      // 做完的那一步停在关着的 Mac 上：不等它
      if step.completedAt != nil, try !runtimeIsConfirmed(session) { return false }
      try requireRuntime(session)
      return true
    }
    let opened = requests.contains { $0.launch?.prompt != nil && $0.status == .known(.succeeded) && !session.caughtUp(with: $0, at: timing.now()) }
    return try opened || talking(to: session)
  }

  private func handedOff(_ leaf: Card) throws -> Bool {
    try leaf.piSessionID != nil || db.first("SELECT 1 FROM deliveryRequests WHERE cardID = ?", [leaf.id]) { _ in true } != nil
  }

  private func launchAgent(_ agent: AgentKind?, on host: String) throws -> AgentKind {
    let agents = try macAgents(on: host)
    guard let agent else {
      return try agents.launchAgent(nil).kind
    }
    if let problem = agents.problems.first(where: { $0.kind == agent }) { throw CueStoreError.agentUnavailable(problem) }
    return agent
  }

  public func opening(of leaf: UUID, _ newSession: Bool) throws -> String {
    guard let card = try find(Card.self, leaf) else { throw CueStoreError.notFound }
    var parts = [card]
    if newSession, let top = try find(Card.self, try topTask(of: leaf)), top.id != leaf { parts.insert(top, at: 0) }
    return parts
      .map { CueVariables.fill($0.body, values: $0.variableValues).trimmingCharacters(in: .whitespacesAndNewlines) }
      .joined(separator: "\n\n")
  }

  func continuableSession(for leaf: UUID, agent: AgentKind?, ignoringEndOf: String? = nil) throws -> SessionState? {
    let top = try topTask(of: leaf)
    guard top != leaf, let task = try find(Card.self, top) else { return nil }
    let ending = Set(try db.query("SELECT targetRef FROM deliveryRequests AS r WHERE \(DeliveryRequest.endingSQL("r")) AND targetRef IS NOT NULL") { $0.text(0) })
    let sessions = try sessionStates(try leaves(of: task).compactMap(\.piSessionID))
    return sessions.values
      .filter { session in (session.sessionID == ignoringEndOf || !ending.contains(session.sessionID)) && agent.map { session.agent == .known($0) } != false }
      .max { $0.stateSince < $1.stateSince }
  }

  public func handoffRequests(for leaves: [UUID]) throws -> [UUID: [DeliveryRequest]] {
    guard !leaves.isEmpty else { return [:] }
    let requests = try select(
      DeliveryRequest.self,
      where: """
        cardID IN (SELECT value FROM json_each(?))
          AND \(Self.bindingCurrent("deliveryRequests")) AND (
          (mode = '\(DeliveryMode.start.rawValue)' AND status != '\(DeliveryStatus.failed.rawValue)'
            AND \(Self.launchUnclaimed) AND \(Self.latestHandoff("deliveryRequests")))
          OR (mode = '\(DeliveryMode.send.rawValue)' AND status NOT IN ('\(DeliveryStatus.failed.rawValue)', '\(DeliveryStatus.succeeded.rawValue)')))
        """, [Self.idList(leaves)], orderBy: "createdAt, rowid")
    return Dictionary(grouping: requests, by: { $0.cardID! })
  }

  public func launchingLeaves(_ leaves: [UUID]) throws -> Set<UUID> {
    Set(try handoffRequests(for: leaves).compactMap { leaf, requests in
      requests.contains { $0.mode == .known(.start) } ? leaf : nil
    })
  }

  func sendingLeaves(_ leaves: [UUID]) throws -> Set<UUID> {
    Set(try handoffRequests(for: leaves).compactMap { leaf, requests in
      requests.contains { $0.mode == .known(.send) } ? leaf : nil
    })
  }

  func launchHost(for project: UUID, preferring host: String?) throws -> String? {
    if let host, try directory(of: project) != nil { return host }
    let hosts = try db.query(
      "SELECT hostID FROM directoryBindings WHERE projectID = ? ORDER BY \(DirectoryBinding.macNameSQL), hostID", [project]) { $0.text(0) }
    return try host.flatMap { hosts.contains($0) ? $0 : nil } ?? hosts.first ?? host ?? workMac()
  }

  public func workMac() throws -> String? {
    if let host = try cueProfile()?.activeHost { return host }
    return try allMacAgents().first?.hostID
  }
}
