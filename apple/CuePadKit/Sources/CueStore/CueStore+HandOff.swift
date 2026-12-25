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
    if cue, let step = try stepInHand(of: card) { throw CueStoreError.stepInHand(try label(of: step)) }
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

  /// `leaf` 所在的任务里手上那一步：在跑、在等回答，或话正交过去。一件任务一次只有一条会话在做，它停下之前 Cue 不开下一步，
  /// 也不把这一步另开一遍（定时又到点）：接着用它的会话会打断它，另开一个会和它在同一个文件夹里改。你自己点开始的不拦。
  private func stepInHand(of leaf: Card) throws -> Card? {
    guard let top = try find(Card.self, try topTask(of: leaf.id)) else { return nil }
    let steps = try leaves(of: top), unfinished = steps.filter { $0.completedAt == nil }
    let handing = try handoffRequests(for: unfinished.map(\.id))
    if let step = try (unfinished + steps.filter { $0.completedAt != nil }).first(where: { try handing[$0.id] != nil || inHand($0, for: leaf, of: top) }) {
      return step
    }
    let current = Set(steps.map(\.id))
    return try select(Card.self, where: "(id = ?1 OR parentID = ?1) AND todoAt IS NOT NULL", [top.id], orderBy: "sortKey, id")
      .first { try leftRunning($0, current: current.contains($0.id), of: top) }
  }

  /// 不再是这一步在用、却还在跑的会话：被换下的、步骤删掉了的。停着在问的不算：它没在改东西；他解绑出去、自成一件事的也不算。
  private func leftRunning(_ card: Card, current: Bool, of top: Card) throws -> Bool {
    let opened = try db.query("SELECT sessionID FROM piSessionStates WHERE createdForTaskID = ?", [card.id]) { $0.text(0) }
    return try Set(card.formerSessionIDs + opened + [card.piSessionID].compactMap(\.self)).contains { id in
      guard !current || id != card.piSessionID, let session = try sessionState(id), session.state.isWorking,
        try taskHolding(id, besides: top.id) == nil else { return false }
      if case .unbound = try departure(of: session) { return false }
      return try runtimeIsConfirmed(session)
    }
  }

  /// 做完的那一步也可能还没停：它的会话还在收尾，或又对它说了一句。它的会话已去做别的任务的，不算这一步的。
  private func inHand(_ step: Card, for leaf: Card, of top: Card) throws -> Bool {
    let requests = try select(
      DeliveryRequest.self, where: "cardID = ? AND mode IN ('\(DeliveryMode.start.rawValue)', '\(DeliveryMode.send.rawValue)')", [step.id])
    if requests.contains(where: \.isOpen) { return true }
    guard let id = step.piSessionID, let session = try sessionState(id), try taskHolding(id, besides: top.id) == nil else { return false }
    if session.state.known?.hasPendingWork == true {
      // 这一步的上一次停着在问：没在改东西，新开的这条接替它（它随之休眠）；答案正送过去的除外，它马上接着跑
      if step.id == leaf.id, session.state == .known(.waitingForUser) { return try !pending(for: session).isEmpty }
      // 做完的那一步、这一步的上一次停在关着的 Mac 上：不等它
      if step.completedAt != nil || step.id == leaf.id, try !runtimeIsConfirmed(session) { return false }
      try requireRuntime(session)
      return true
    }
    return try !pending(for: session).isEmpty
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
