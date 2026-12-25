import Foundation

public enum CallRefusal: Error, Equatable {
  /// 号不是他或 Cue 对会话说的一句话
  case unknownTicket
  /// 收到这句话的会话自己就是叫来帮忙的：一层，不接着往下叫
  case helping
  case notMentioned(AgentKind)
  case notInstalled(AgentKind)
  /// 上一次叫它的还没了结
  case busy(AgentKind)
  /// 它手上是别的：他正直接对它说着，或它自己接着做的
  case occupied(AgentKind)
  case neverCalled(AgentKind)
}

/// 他在话里点了名（`@Codex`，`AgentMention`），做这句话的会话就能叫那一家来帮忙（`cuepad call`）。
/// 叫来的是一条普通的托管会话，只多记一件事：谁叫来的（`SessionState.calledBy`）。它不挂任务，归属（`sessionOwners`）与休眠（`need`）都从这一件推出来；
/// 同一条会话再叫同一家，接着用原来那条。每一次叫人记在那句投送的来源里（`CallOrigin`）：没了结的没有 `CallStop`，了结时写一次，不再变。
extension CueStore {
  /// `ticket` 是他点名的那句话的投送编号，随那句话交给会话（`SessionBrief.calls`）：看号就知道是哪条会话在叫、他点没点名，
  /// 不靠认进程，几条会话共用一个进程的家也叫得了。
  @discardableResult
  public func call(_ agent: AgentKind, saying text: String, ticket: UUID) throws -> DeliveryRequest {
    try write {
      let (said, id) = try mention(ticket)
      guard AgentMention.agents(in: said).contains(agent) else { throw CallRefusal.notMentioned(agent) }
      guard let caller = try sessionState(id) else { throw CallRefusal.unknownTicket }
      guard caller.calledBy == nil else { throw CallRefusal.helping }
      guard try macAgents(on: caller.hostID).agents.contains(where: { $0.kind == agent }) else { throw CallRefusal.notInstalled(agent) }
      if try placedCalls(by: id).contains(where: { $0.agent == agent && $0.isOpen }) { throw CallRefusal.busy(agent) }
      guard let helper = try helpers(of: id).last(where: { $0.agent == .known(agent) }) else {
        let launch = LaunchRequest(project: caller.projectID ?? Project.defaultID, prompt: text, token: UUID().uuidString, agent: agent)
        return try insertDelivery(launch.stored, to: SendTarget(kind: .piSession, name: agent.name, ref: nil), on: caller.hostID, mode: .start,
          origin: .call(CallOrigin(caller: id, ticket: ticket)))
      }
      if try helper.state.known?.hasPendingWork == true || pending(for: helper).contains(where: { $0.asker != id }) { throw CallRefusal.occupied(agent) }
      let over = helper.state == .known(.ended) ? nil : helper.askedBy == nil ? helper.yourStop : helper.askedOver
      return try insertDelivery(
        text, to: SendTarget(kind: .piSession, name: helper.title, ref: helper.sessionID), on: caller.hostID, mode: .send,
        origin: .call(CallOrigin(caller: id, ticket: ticket, over: over)))
    }
  }

  /// 不带话再跑一次，等的是还没了结的那次（他插了话、号换了，手上的还是它）；都了结了就是凭这个号最近叫的。
  public func lastCall(of agent: AgentKind, ticket: UUID) throws -> UUID {
    let calls = try placedCalls(by: try mention(ticket).session).filter { $0.agent == agent }
    guard let last = calls.first(where: \.isOpen) ?? calls.last(where: { $0.origin.ticket == ticket }) else { throw CallRefusal.neverCalled(agent) }
    return last.id
  }

  /// 号对应的那句话与收到它的会话。别的会话说的不算：他没点名。
  private func mention(_ ticket: UUID) throws -> (said: String, session: String) {
    if let request = try deliveryRequest(ticket), request.asker == nil {
      let opened = try request.launch.flatMap { launch in try select(SessionState.self, where: "launchToken = ?", [launch.token]).first }
      if let session = request.target.ref ?? opened?.sessionID { return (request.launch?.prompt ?? request.content, session) }
    }
    if let record = try select(SendRecord.self, where: "deliveryID = ?", [ticket]).first, record.origin?.known?.asker == nil,
      let session = record.targetRef { return (record.content, session) }
    throw CallRefusal.unknownTicket
  }

  /// 在这条会话里能点名的几家，它自己这家排最后；叫来帮忙的叫不了别人。
  public func callable(from session: SessionState) throws -> [AgentKind] {
    guard session.calledBy == nil else { return [] }
    let kinds = try macAgents(on: session.hostID).agents.map(\.kind)
    return kinds.filter { .known($0) != session.agent } + kinds.filter { .known($0) == session.agent }
  }

  /// 这条会话叫来帮忙的几条，先叫的在前。
  public func helpers(of sessionID: String) throws -> [SessionState] {
    try narrow(.piSessionStates, column: "calledBy", candidates: "calledBy = ?", arguments: [sessionID], to: { _ in true }) { _ in
      try select(SessionState.self, where: "calledBy = ?", [sessionID], orderBy: "createdAt, id")
    }
  }

  /// 叫它们的那条休眠了的，做完也休眠（`need`）。
  func settleHelpers(of sessionID: String) throws {
    for helper in try helpers(of: sessionID) where helper.canEnd { try settleSession(helper.sessionID) }
  }
}

/// 一次叫人，记在那句投送的来源里（`DeliveryOrigin.call`），存成 `<ticket>:<over>:<stop>:<caller>`。
public struct CallOrigin: Hashable, Sendable {
  /// 叫它来的那条会话
  public var caller: String
  /// 他点名的那句话的投送编号
  public var ticket: UUID
  /// 叫它那一刻他眼里它的那一停：他直接问它、还没读的回答，不因为它又被叫去做事就算读过。
  /// 上一轮也是替别人做的，沿用那次记下的；新开的、休眠了的没有可读的，不记
  var over: YourStop?
  /// 停在哪，还没了结的没有
  public var stop: CallStop?

  init(caller: String, ticket: UUID, over: YourStop? = nil) {
    (self.caller, self.ticket, self.over) = (caller, ticket, over)
  }

  init?(_ stored: Substring) {
    let parts = stored.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
    guard parts.count == 4, let ticket = UUID(uuidString: String(parts[0])), !parts[3].isEmpty else { return nil }
    self.init(caller: String(parts[3]), ticket: ticket, over: YourStop(parts[1]))
    stop = CallStop(parts[2])
  }

  var stored: String { "\(ticket.uuidString.lowercased()):\(over?.stored ?? ""):\(stop?.stored ?? ""):\(caller)" }
}

/// 一次叫人停在哪：帮手照着它做的那一段到头（`concludeCall`）、或他停下（`cutCalls`）的那一刻记下，之后帮手再做什么、他再进去聊什么都不改它。
public struct CallStop: Hashable, Sendable {
  public var since: Date
  /// 歇下、出错、被打断（他停下的也是）或结束了
  public var state: WorkState
  /// 最后那一轮何时开的：它的回答读没读进来按它认，同 `SessionState.answered`
  var turn: Date?
  /// 他中途插过话时，最后开轮的那句（投送编号）：回答在它之后
  var by: UUID?

  init(since: Date, state: WorkState, turn: Date?, by: UUID?) {
    self.since = since
    self.state = state
    self.turn = turn
    self.by = by
  }

  init?(_ stored: Substring) {
    let parts = stored.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 4, let since = Self.date(parts[0]), let state = WorkState(rawValue: String(parts[1])) else { return nil }
    self.init(since: since, state: state, turn: Self.date(parts[2]), by: UUID(uuidString: String(parts[3])))
  }

  var stored: String { "\(since.stored)/\(state.rawValue)/\(turn.map { "\($0.stored)" } ?? "")/\(by?.uuidString.lowercased() ?? "")" }

  private static func date(_ ms: Substring) -> Date? { Int64(ms).map { Date(timeIntervalSince1970: Double($0) / 1000) } }
}

/// 库里的一次叫人。请求清掉之后按发送记录认，那时早已交到。
struct PlacedCall {
  enum Phase {
    /// 还没交出去，或交了还没对上
    case waiting
    /// 没交到。没确认的也算：对话里读到它就改记送到（`confirmDeliveries`）
    case missed
    /// 交到了，帮手在做
    case running
    case over(CallStop)
  }

  var id: UUID, origin: CallOrigin
  var agent: AgentKind, helper: SessionState?
  var text: String, at: Date
  var request: DeliveryRequest?

  var phase: Phase {
    if let stop = origin.stop { return .over(stop) }
    // 帮手此刻这一轮就是照着它开的：投送记成什么都已交到
    if helper?.turnOpener?.delivery == id { return .running }
    guard let request else { return .running }
    switch request.status.known {
    case .failed, .unconfirmed: return .missed
    case .succeeded: return .running
    case .pending, .preparing, .executing, .confirming, nil: return .waiting
    }
  }

  var isRunning: Bool { if case .running = phase { true } else { false } }
  var isOpen: Bool { if case .waiting = phase { true } else { isRunning } }
}

extension CueStore {
  /// 这条会话叫过的每一次，先叫的在前。
  func placedCalls(by caller: String) throws -> [PlacedCall] {
    let helpers = try helpers(of: caller), calls = "origin LIKE \(DeliveryOrigin.calledSQL) || ':' || ?"
    let requests = try select(DeliveryRequest.self, where: calls, [caller]).compactMap { request -> PlacedCall? in
      guard case .call(let origin) = request.origin?.known else { return nil }
      let launch = request.launch, helper = helpers.first { launch == nil ? $0.sessionID == request.target.ref : $0.launchToken == launch?.token }
      guard let agent = launch?.agent ?? helper?.agent.known else { return nil }
      return PlacedCall(
        id: request.id, origin: origin, agent: agent, helper: helper, text: launch?.prompt ?? request.content, at: request.createdAt, request: request)
    }
    let records = try helpers.isEmpty ? [] : select(SendRecord.self, where: calls, [caller]).compactMap { record -> PlacedCall? in
      guard case .call(let origin) = record.origin?.known, let id = record.deliveryID, !requests.contains(where: { $0.id == id }),
        let helper = helpers.first(where: { $0.sessionID == record.targetRef }), let agent = helper.agent.known else { return nil }
      return PlacedCall(id: id, origin: origin, agent: agent, helper: helper, text: record.content, at: record.sentAt)
    }
    return (requests + records).sorted { ($0.at, $0.id.uuidString) < ($1.at, $1.id.uuidString) }
  }

  /// 帮手正在做的那次：至多一次（`call` 等它了结了才让再叫）。
  private func runningCalls(of helper: SessionState) throws -> [PlacedCall] {
    guard let caller = helper.calledBy else { return [] }
    return try placedCalls(by: caller).filter { $0.helper?.sessionID == helper.sessionID && $0.isRunning }
  }

  /// 会话的一轮到了头：从在做（或停下来问他）停下了，开工与停下落在一次写入里，或进程没了、结束了（交到了还没开工的也到头）。
  /// 是叫来帮忙的，正照着做的那次就停在这里。`stored` 是写之前的那一行；在写下那一停的同一次写入里记，之后不靠推。
  func concludeCall(of sessionID: String, after stored: SessionState?) throws {
    guard let helper = try sessionState(sessionID), helper.calledBy != nil, let state = helper.state.known, !state.hasPendingWork else { return }
    let before = stored?.state.known, newer = (helper.turnStartedAt ?? .distantPast) > (stored?.turnStartedAt ?? .distantPast)
    guard before?.hasPendingWork == true || newer || (WorkState.closed.contains(state) && before != state) else { return }
    for call in try runningCalls(of: helper) {
      try conclude(call, CallStop(since: helper.stateSince, state: state, turn: helper.turnStartedAt, by: lastSaid(over: call)))
    }
  }

  /// 在对话里读到了才记成送到的（`confirmDeliveries`）：帮手已在那之后停下，没有下一停可等，就停在这一停。
  func concludeLanded(_ ids: Set<UUID>, in sessionID: String) throws {
    guard let host, let helper = try sessionState(sessionID), helper.hostID == host, let state = helper.state.known, !state.hasPendingWork else { return }
    for call in try runningCalls(of: helper) where ids.contains(call.id) {
      let landed = try db.first("SELECT at FROM piMessages WHERE sessionID = ? AND deliveryID = ? ORDER BY seq", [sessionID, call.id]) { $0.date(0) }
      guard WorkState.closed.contains(state) || landed.map({ $0 < helper.stateSince }) == true else { continue }
      try conclude(call, CallStop(since: helper.stateSince, state: state, turn: helper.turnStartedAt, by: lastSaid(over: call)))
    }
  }

  private func conclude(_ call: PlacedCall, _ stop: CallStop) throws {
    var origin = call.origin
    origin.stop = stop
    let stored = DeliveryOrigin.call(origin).rawValue
    try db.run("UPDATE deliveryRequests SET origin = ?1, modifiedAt = MAX(modifiedAt + 1, ?2) WHERE id = ?3", [stored, stamp, call.id])
    try db.run("UPDATE sendRecords SET origin = ?1, modifiedAt = ?2 WHERE deliveryID = ?3", [stored, stamp, call.id])
  }

  /// 他中途插过话：此刻开轮的是那句。会落进对话的才算（斜杠命令、他在别的客户端里说的都不带投送编号落进去）；
  /// 对话里排在这次叫人之前的不算，那是上一次的，库里的开轮者还没来得及换。
  private func lastSaid(over call: PlacedCall) throws -> UUID? {
    guard let helper = call.helper, let opener = helper.turnOpener?.delivery, opener != call.id else { return nil }
    return try db.first(
      """
      SELECT 1 FROM (
        SELECT 1 FROM deliveryRequests WHERE id = ?1 AND mode IN (\(DeliveryMode.landsAsMessageSQL)) UNION ALL SELECT 1 FROM sendRecords WHERE deliveryID = ?1)
      WHERE NOT EXISTS (
        SELECT 1 FROM piMessages earlier JOIN piMessages asked ON asked.sessionID = earlier.sessionID AND asked.seq > earlier.seq
        WHERE earlier.sessionID = ?3 AND earlier.deliveryID = ?1 AND asked.deliveryID = ?2)
      """, [opener, call.id, helper.sessionID]) { _ in opener }
  }

  /// 他停下（或点名结束）了 `caller`：它叫的、还没了结的到此为止，还没交出去的不交。交回这几句，此刻照着它们做的帮手由宿主停（`MacExecutor`）。
  public func cutCalls(by caller: String) throws -> Set<UUID> {
    try write {
      let open = try placedCalls(by: caller).filter(\.isOpen)
      for call in open { try cut(call) }
      return Set(open.map(\.id))
    }
  }

  /// 他直接停下了 `helper`：它正在做的那次到此为止。停它之前记，它随后歇下就不会记成答完。
  public func cutCalls(to helper: String) throws { try write { try cutCallsInTransaction(to: helper) } }

  func cutCallsInTransaction(to helper: String) throws {
    for call in try sessionState(helper).map(runningCalls(of:)) ?? [] { try cut(call) }
  }

  private func cut(_ call: PlacedCall) throws {
    try conclude(call, CallStop(since: stamp, state: .interrupted, turn: call.helper?.turnStartedAt, by: lastSaid(over: call)))
    try db.run(
      """
      UPDATE deliveryRequests SET status = '\(DeliveryStatus.failed.rawValue)', failure = ?1, completedAt = ?2, modifiedAt = MAX(modifiedAt + 1, ?2)
      WHERE id = ?3 AND status IN (\(DeliveryStatus.waitingSQL))
      """, [DeliveryPreparation.abandoned.stored, stamp, call.id])
  }

  func placedCall(_ id: UUID) throws -> PlacedCall? {
    guard case .call(let origin) = try deliveryOrigins(among: [id])[id] else { return nil }
    return try placedCalls(by: origin.caller).first { $0.id == id }
  }
}
