import CueText
import Foundation

extension CueStore {
  public func upsertSession(_ session: IndexedSession, checkpoint: Data? = nil, host: String) throws {
    _ = try write { try upsertSessionRows([SessionUpsert(session: session, checkpoint: checkpoint, transcript: nil)], host: host) }
  }

  /// 交回接不上的会话：只读出了新得的几句，库里那段却不是整段（安静满 7 天清掉了、别的 Mac 清掉同步过来、之前有内容没写成）。
  /// 这一条没写，调用方要从头读出整段再写
  public func upsertSessions(_ batch: [SessionUpsert], host: String) async throws -> Set<String> {
    try await write(showing: batch.flatMap { $0.transcript?.works ?? [] }) { try upsertSessionRows(batch, host: host) }
  }

  public func seedSession(_ session: IndexedSession, host: String) throws {
    try write {
      guard try find(IndexedSession.self, session.id) == nil else { return }
      _ = try upsertSessionRows([SessionUpsert(session: session, checkpoint: nil, transcript: nil)], host: host)
    }
  }

  private func upsertSessionRows(_ batch: [SessionUpsert], host: String) throws -> Set<String> {
    let assignments = IndexedSession.columns.names.dropFirst().map { "\($0) = excluded.\($0)" }.joined(separator: ", ")
    let columns = IndexedSession.columns.names + ["checkpoint", "transcribed"]
    let bound = try boundDirectories(), agents = try macAgents(on: host)
    var broken: Set<String> = []
    for item in batch {
      if item.missed { try unmarkTranscribed(item.session.id) }
      if !item.whole, item.transcript?.messages.isEmpty == false, try !isTranscribed(item.session.id) {
        broken.insert(item.session.id)
        continue
      }
      try writeSessionHistory(item.session, host: host, bound: bound, agents: agents)
      if let transcript = item.transcript { try applyTranscript(transcript) }
      try db.run(
        """
        INSERT INTO piSessions (\(columns.joined(separator: ", "))) VALUES (\(columns.map { _ in "?" }.joined(separator: ", ")))
        ON CONFLICT(id) DO UPDATE SET \(assignments),
          checkpoint = COALESCE(excluded.checkpoint, piSessions.checkpoint), transcribed = COALESCE(excluded.transcribed, piSessions.transcribed)
        """, item.session.bindings + [item.checkpoint.sqlValue, item.whole ? .int(1) : .null])
    }
    return broken
  }

  /// 只补对话：从头读出的整段，写给库里还缺着它的会话，名字与时刻不动。读的工夫里从库里删掉了、别处已经补上的，不写
  public func restoreTranscript(_ transcript: SessionTranscript) async throws {
    try await write(showing: transcript.works) {
      guard try db.first("SELECT 1 FROM piSessions WHERE id = ? AND transcribed IS NULL", [transcript.sessionID], { _ in true }) == true else { return }
      try applyTranscript(transcript)
      try db.run("UPDATE piSessions SET transcribed = 1 WHERE id = ?", [transcript.sessionID])
    }
  }

  /// 库里这段不当整段了：下一次读到它时从头读
  public func markTranscriptBroken(of session: String) throws {
    try write { try unmarkTranscribed(session) }
  }

  private func unmarkTranscribed(_ session: String) throws {
    try db.run("UPDATE piSessions SET transcribed = NULL WHERE id = ?", [session])
  }

  /// 库里这个会话的对话是整段，可以接着往后写
  public func isTranscribed(_ session: String) throws -> Bool {
    try db.first("SELECT 1 FROM piSessions WHERE id = ? AND transcribed IS NOT NULL", [session]) { _ in true } ?? false
  }

  public func brokenTranscripts(of agent: AgentKind) throws -> Set<String> {
    Set(try db.query("SELECT id FROM piSessions WHERE agent = ? AND transcribed IS NULL", [agent.rawValue]) { $0.text(0) })
  }

  public func deliveryHistoryFiles(on host: String) throws -> Set<URL> {
    let unsettled = "r.hostID = ?1 AND r.status NOT IN ('\(DeliveryStatus.succeeded.rawValue)', '\(DeliveryStatus.failed.rawValue)')"
    return Set(try db.query(
      """
      SELECT path FROM piSessions p WHERE p.agent IN (\(sqlList(AgentKind.allCases.filter { $0.deliveryProof != .unknowable }))) AND p.id IN (
        SELECT r.targetRef FROM deliveryRequests r WHERE \(unsettled) AND r.mode = 'send'
        UNION
        SELECT s.sessionID FROM deliveryRequests r JOIN piSessionStates s ON s.launchToken = \(Self.launchToken("r"))
        WHERE \(unsettled) AND r.mode = 'start')
      """, [host]) { URL(filePath: $0.text(0)) })
  }

  @discardableResult
  public func retainSessions(paths: Set<String>, agent: AgentKind, host: String) throws -> Int {
    try dropSessions(of: agent, host: host) { !paths.contains($0.path) }
  }

  /// 它那边已经没有了的这几条。问它的工夫里新来的不在里面，碰不到
  public func dropSessions(_ gone: Set<String>, of agent: AgentKind, host: String) throws {
    _ = try dropSessions(of: agent, host: host) { gone.contains($0.id) }
  }

  private func dropSessions(of agent: AgentKind, host: String, where gone: (_ session: (id: String, path: String)) -> Bool) throws -> Int {
    try write {
      let indexed = try db.query("SELECT id, path FROM piSessions WHERE agent = ?", [agent.rawValue]) { (id: $0.text(0), path: $0.text(1)) }
      let retained = agent.deliveryProof != .unknowable ? Set(try deliveryHistoryFiles(on: host).map(\.path)) : []
      let stale = indexed.filter { gone($0) && !retained.contains($0.path) }
      for (id, _) in stale { try db.run("DELETE FROM piSessions WHERE id = ?", [id]) }
      try db.run(
        """
          DELETE FROM piSessionStates WHERE hostID = ? AND (state = ? OR state = ? AND hosted IS NULL) AND agent = ? AND sessionID NOT IN (SELECT id FROM piSessions)
          """,
        [host, WorkState.ended.rawValue, WorkState.interrupted.rawValue, agent.rawValue])
      let unrecorded = try select(
        IndexedSession.self, where: "NOT EXISTS (SELECT 1 FROM piSessionStates s WHERE s.sessionID = piSessions.id)")
      let bound = try boundDirectories(), agents = try macAgents(on: host)
      for session in unrecorded { try writeSessionHistory(session, host: host, bound: bound, agents: agents) }
      return stale.count
    }
  }

  public func deleteSessions(of agent: AgentKind, keepingHostedOn host: String) throws {
    try write {
      try db.run(
        "DELETE FROM piSessions WHERE agent = ? AND id NOT IN (\(Self.hostedSessionsSQL))", [agent.rawValue, host, agent.rawValue])
    }
  }

  public func hostedSessionIDs(of agent: AgentKind, host: String) throws -> Set<String> {
    Set(try db.query(Self.hostedSessionsSQL, [host, agent.rawValue]) { $0.text(0) })
  }

  private static let hostedSessionsSQL = "SELECT sessionID FROM piSessionStates WHERE hostID = ? AND agent = ? AND \(hostedOrLaunched)"

  static let hostedOrLaunched = "(hosted = 1 OR launchToken IS NOT NULL)"

  public func indexedSession(_ id: String) throws -> IndexedSession? { try find(IndexedSession.self, id) }

  private func writeSessionHistory(_ session: IndexedSession, host: String, bound: [BoundDirectory], agents: MacAgents) throws {
    let id = SessionState.recordID(sessionID: session.id)
    let cwd = URL(filePath: session.cwd, directoryHint: .isDirectory)
    let folder = Self.folderName(ofWorkingDirectory: session.cwd)
    let projectID = session.cwd.isEmpty ? nil : Self.projectID(containing: cwd, in: bound)
    let now = stamp
    let model = session.model.map { agents.agent(session.agent)?.models.option($0) ?? ModelOption(key: $0, name: "", thinkingLevels: []) }
    guard let existing = try find(SessionState.self, id) else {
      _ = try insert(SessionState(
        id: id, sessionID: session.id, hostID: host, title: session.title, projectID: projectID, state: .known(.ended), detail: nil,
        folder: folder, lastPrompt: nil, lastReply: nil, question: nil, notify: nil, stateSince: session.lastActivityAt,
        busySince: nil, createdAt: now, modifiedAt: now, model: model, thinking: session.thinking.map(Open.init(rawValue:)),
        agent: .known(session.agent)))
      return
    }
    guard existing.state == .known(.ended) else { return }
    let sameModel = "(json_extract(model, '$.provider') IS ?8 AND json_extract(model, '$.id') IS ?9)"
    try db.run(
      """
      UPDATE piSessionStates SET title = ?1, folder = ?2, projectID = ?3, stateSince = MAX(stateSince, ?4), modifiedAt = ?5,
        model = CASE WHEN ?7 IS NULL OR \(sameModel) THEN model ELSE ?7 END, thinking = COALESCE(?10, thinking)
      WHERE id = ?6 AND (title IS NOT ?1 OR folder IS NOT ?2 OR projectID IS NOT ?3 OR stateSince < ?4
        OR (?7 IS NOT NULL AND NOT \(sameModel)) OR (?10 IS NOT NULL AND thinking IS NOT ?10))
      """,
      [session.title, folder, projectID, session.lastActivityAt, now, id, model.map(JSONColumn.encode), model?.key.provider, model?.key.id, session.thinking])
  }
}

extension CueStore {
  public func checkpoint(of session: String) throws -> Data? {
    try db.first("SELECT checkpoint FROM piSessions WHERE id = ?", [session]) { $0.blobOrNil(0) } ?? nil
  }

  public func indexStarts() throws -> [String: IndexedSessionStart] {
    let rows = try db.query("SELECT path, id, checkpoint, transcribed IS NOT NULL FROM piSessions") {
      ($0.text(0), IndexedSessionStart(id: $0.text(1), checkpoint: $0.blobOrNil(2), transcribed: $0.int(3) != 0))
    }
    return Dictionary(rows, uniquingKeysWith: { first, _ in first })
  }

  public func indexedSessions() throws -> [IndexedSession] {
    try select(IndexedSession.self, orderBy: "lastActivityAt DESC, id")
  }
}
