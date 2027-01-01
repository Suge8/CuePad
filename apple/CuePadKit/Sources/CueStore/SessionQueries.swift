import Foundation

extension CueStore {
  public func sessionPage(_ query: SessionQuery) throws -> SessionListPage {
    let (condition, arguments) = try condition(query)
    // 只有一种状态的范围里"已结束的排后面"是常量，留着它 SQLite 就不走按状态的索引、把整个范围排一遍（真实库已结束的一页 17 万步对 3 千步）
    let endedLast = query.scope == .all || query.scope == .current ? "state = '\(WorkState.ended.rawValue)', " : ""
    let states = try select(
      SessionState.self, where: condition, arguments, orderBy: "\(endedLast)stateSince DESC, id", limit: query.limit, offset: query.offset,
      selection: SessionState.listed)
    // 第一页没装满就是全部，不必再数一遍。
    let total =
      query.offset == 0 && states.count < query.limit
      ? states.count : try db.first("SELECT count(*) FROM piSessionStates WHERE \(condition)", arguments) { Int($0.int(0)) } ?? 0
    return SessionListPage(items: try listItems(states), total: total)
  }

  private static let home = """
    CASE WHEN projectID IN (SELECT id FROM projects WHERE deletedAt IS NULL) THEN projectID ELSE '\(Project.defaultID.uuidString.lowercased())' END
    """

  private func condition(_ query: SessionQuery) throws -> (String, [any SQLBindable]) {
    var conditions: [String] = []
    var arguments: [any SQLBindable] = []
    switch query.scope {
    case .live: conditions.append(WorkState.outsideSQL([.ended]))
    case .ended: conditions.append("state = '\(WorkState.ended.rawValue)'")
    case .all: break
    case .current:
      conditions.append(
        """
        (\(WorkState.outsideSQL([.ended])) OR sessionID IN (SELECT targetRef FROM deliveryRequests
          WHERE targetKind = '\(SendTargetKind.piSession.rawValue)' AND mode IN (\(sqlList(DeliveryMode.toSession)))))
        """)
    }
    if let text = query.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
      let pattern = "%" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%")
        .replacingOccurrences(of: "_", with: "\\_") + "%"
      let named = Project.nameMatch(text, stored: "name LIKE ? ESCAPE '\\'")
      conditions.append(
        """
        (title LIKE ? ESCAPE '\\' OR folder LIKE ? ESCAPE '\\' OR lastPrompt LIKE ? ESCAPE '\\'
          OR \(Self.home) IN (SELECT id FROM projects WHERE \(named.sql)))
        """)
      arguments += [pattern, pattern, pattern, pattern] + named.arguments
    }
    if let project = query.project {
      conditions.append(project == Project.defaultID ? "\(Self.home) = ?" : "projectID = ?")
      arguments.append(project)
    }
    if let token = query.launchToken {
      conditions.append("launchToken = ?")
      arguments.append(token)
    }
    if let id = query.id {
      conditions.append("id = ?")
      arguments.append(id)
    }
    if !query.excluding.isEmpty {
      // 按行的 id 排除：它在按状态的索引里，数"更早的"有多少条时不必为每一行回表（真实库 4 千多条已结束）。
      conditions.append("id NOT IN (SELECT value FROM json_each(?))")
      arguments.append(Self.idList(query.excluding))
    }
    if !query.helpers { conditions.append("id NOT IN (SELECT id FROM piSessionStates WHERE calledBy IS NOT NULL)") }
    if query.pinned {
      conditions.append("sessionID IN (SELECT value FROM json_each(?))")
      arguments.append(Self.idList(try pinnedSessions()))
    }
    return (conditions.isEmpty ? "1" : conditions.joined(separator: " AND "), arguments)
  }

  /// 会话页的那一个会话：整行都读，这一轮的过程要摆。
  public func sessionItem(_ id: UUID) throws -> SessionListItem? {
    let states = try narrow(.piSessionStates, column: "id", candidates: "id = ?", arguments: [id], to: { _ in true }) { _ in
      try select(SessionState.self, where: "id = ?", [id]).map(withProcess)
    }
    return try listItems(states).first
  }

  /// 交出去的会话那份（看板、任务行、侧栏）：与 `sessionPage` 一样只读列表摆的列（`SessionState.listed`）。
  public func sessionItems(sessionIDs: [String]) throws -> [String: SessionListItem] { try items(among: sessionIDs, where: "1", column: "sessionID") { _ in true } }

  /// 同上，只有结束了的那几条：还活着的天天在变，它们变了碰不到这次读取。
  public func endedItems(among sessionIDs: [String]) throws -> [String: SessionListItem] {
    let ended = WorkState.ended.rawValue
    return try items(among: sessionIDs, where: "state = '\(ended)'", column: "state") { $0 == ended }
  }

  private func items(
    among sessionIDs: [String], where condition: String, column: String, to includes: @escaping @Sendable (String) -> Bool
  ) throws -> [String: SessionListItem] {
    guard !sessionIDs.isEmpty else { return [:] }
    let states = try narrow(
      .piSessionStates, column: column, candidates: "sessionID IN (SELECT value FROM json_each(?)) AND \(condition)", arguments: [Self.idList(sessionIDs)], to: includes
    ) { rows in
      try select(SessionState.self, where: "rowid IN (SELECT value FROM json_each(?))", [Self.idList(rows)], selection: SessionState.listed)
    }
    return Dictionary(try listItems(states).map { ($0.state.sessionID, $0) }, uniquingKeysWith: { first, _ in first })
  }

  public func sessionCount() throws -> Int {
    try db.first("SELECT count(*) FROM piSessionStates") { Int($0.int(0)) } ?? 0
  }

  private func listItems(_ states: [SessionState]) throws -> [SessionListItem] {
    let states = try markStops(states), ids = states.map(\.sessionID)
    let projects = Dictionary(uniqueKeysWithValues: try self.projects().map { ($0.id, $0) })
    let deliveries = try latestDeliveries(to: ids)
    let renames = try latestRenames(to: ids)
    let unsettled = try unsettledTalk(to: ids)
    let owners = try sessionOwners(ids), helpers = Dictionary(uniqueKeysWithValues: states.map { ($0.sessionID, $0.helperName) })
    let tasks = Dictionary(uniqueKeysWithValues: owners.map { id, owner in
      let name = TaskName(task: owner.task, step: owner.leaf, session: nil)
      return (id, SessionTask(
        id: owner.task.id, project: owner.task.projectID, isPinned: owner.task.isPinned, title: name.title,
        leaf: owner.leaf.id, step: helpers[id].flatMap(\.self) ?? name.step, isDone: owner.leaf.completedAt != nil))
    })
    return states.map {
      SessionListItem(
        state: $0, project: $0.projectID.flatMap { projects[$0] }, delivery: deliveries[$0.sessionID], rename: renames[$0.sessionID],
        unsettled: unsettled[$0.sessionID] ?? [], task: tasks[$0.sessionID])
    }
  }

  /// 置顶的那几件事的会话。只跟着任务走：单独一句，会话自己变了不必重算归属。
  private func pinnedSessions() throws -> [String] {
    try db.query("SELECT o.sessionID FROM (\(Self.sessionOwnerTops(where: "1"))) o JOIN cards t ON t.id = o.top WHERE t.isPinned = 1") { $0.text(0) }
  }

  /// 先等的在前：会话条、看板、岛与小组件的「第一件等你的」都按这个次序。
  func sessionsAskingYou() throws -> [SessionState] {
    let cue = try cueDuty()
    let waiting = WorkState.waitingForUser.rawValue
    let asking = try narrow(.piSessionStates, column: "state", candidates: "state = '\(waiting)'", to: { $0 == waiting }) { rows in
      try sessions(rows).filter { $0.asksYou(cue) }
    }
    return try markStops(asking).filter { $0.asksYou(cue) }.sorted { ($0.stateSince, $0.sessionID) < ($1.stateSince, $1.sessionID) }
  }

  /// 停着的几条里，正在结束的、手上的事都收尾了要随任务休眠的（`need`）、手上的事被他收回待办的盖上 `leaving`：它的 Mac 睡着、还没来得及请它休眠时，
  /// 他点完成的那件也当场走开。手上还有事、他的话却没送到的盖上 `stranded`。几件等你、每一行写什么都读盖过的，两边对得上。
  func markStops(_ sessions: [SessionState]) throws -> [SessionState] {
    let stopped = sessions.filter { $0.state.known?.isStopped == true }, lost = try undelivered(), silent = sessions.filter { lost[$0.sessionID] != nil }
    guard !stopped.isEmpty || !silent.isEmpty else { return sessions }
    let staying = Set(try notEnding(stopped).map(\.sessionID)), work = try openWork(of: (stopped + silent).map(\.sessionID))
    let leaving = Set(try stopped.filter { session in
      let id = session.sessionID
      return try !staying.contains(id) || (work.keeping.contains(id) ? !work.inHand.contains(id) : need(of: session) == .sleep)
    }.map(\.sessionID))
    return try sessions.map { session in
      var session = session
      session.leaving = leaving.contains(session.sessionID)
      if !session.leaving, work.inHand.contains(session.sessionID), session.state.known.map(SessionState.strandedStops.contains) == true,
        lost[session.sessionID] != nil, try !hearing(session) {
        session.stranded = try lost[session.sessionID].flatMap { said in
          try (said.isLast && session.stateSince <= said.at) || said.at > sessionMarks(session.sessionID).seen ?? .distantPast ? said.at : nil
        }
      }
      return session
    }
  }

  /// 他对各条会话说的话里最近没送到的一句：哪一刻有的结果，之后又说过别的没有。说不准送到没有的只算最后一句。
  /// Cue 说的由 Cue 管（`cueChanges`），叫来帮忙的由叫它的那条管。
  private func undelivered() throws -> [String: (at: Date, isLast: Bool)] {
    let said = { (row: String) in "\(row).targetKind = '\(SendTargetKind.piSession.rawValue)' AND \(row).mode IN (\(sqlList(DeliveryMode.toSession)))" }
    return Dictionary(try db.query(
      """
      SELECT targetRef, at, isLast FROM (
        SELECT r.targetRef, COALESCE(r.completedAt, r.modifiedAt) AS at, r.status, r.createdAt, r.rowid AS row, NOT EXISTS (
          SELECT 1 FROM deliveryRequests AS n WHERE n.targetRef = r.targetRef AND \(said("n")) AND (n.createdAt, n.rowid) > (r.createdAt, r.rowid)) AS isLast
        FROM deliveryRequests AS r WHERE r.status IN (\(sqlList([DeliveryStatus.failed, .unconfirmed]))) AND \(said("r")) AND r.origin IS NULL)
      WHERE isLast OR status = '\(DeliveryStatus.failed.rawValue)' ORDER BY createdAt, row
      """) { ($0.text(0), (at: $0.date(1), isLast: $0.int(2) == 1)) }) { $1 }
  }

  func notEnding(_ sessions: [SessionState]) throws -> [SessionState] {
    guard !sessions.isEmpty else { return sessions }
    let ending = Set(try db.query(
      "SELECT r.targetRef FROM deliveryRequests AS r WHERE r.targetRef IN (SELECT value FROM json_each(?)) AND \(DeliveryRequest.endingSQL("r"))",
      [Self.idList(sessions.map(\.sessionID))]) { $0.text(0) })
    return sessions.filter { !ending.contains($0.sessionID) }
  }

  /// 停下来等他、又不是在问他的：留给他回的，与他的话没送到的（`SessionState.stranded`，歇着、休眠的都算）。
  public func sessionsAwaitingReply() throws -> [SessionState] {
    let cue = try cueDuty(), resting = SessionState.leftStops
    let left = try narrow(
      .piSessionStates, column: "state", candidates: "state IN (\(sqlList(resting))) AND (turnByCue = 0 OR sessionID NOT IN (SELECT value FROM json_each(?)))",
      arguments: [Self.idList(cue.neverYours)], to: { WorkState(rawValue: $0).map(resting.contains) == true }
    ) { rows in try sessions(rows).filter { $0.awaitsReply(cue) } }
    let stranded = try sessionStates(Array(undelivered().keys)).values.filter { session in !left.contains { $0.id == session.id } }
    return try markStops(left + stranded).filter { session in
      try session.stranded != nil || (session.awaitsReply(cue) && !hearing(session))
    }
    .sorted { ($0.waitsSince, $0.sessionID) < ($1.waitsSince, $1.sessionID) }
  }

  /// 有话正送给它，或刚送到、它还没开工。
  private func hearing(_ session: SessionState) throws -> Bool {
    try pending(for: session).contains { $0.mode.known.map(DeliveryMode.toSession.contains) == true }
  }

  func sessions(_ rows: Set<Int64>) throws -> [SessionState] {
    rows.isEmpty ? [] : try select(SessionState.self, where: "rowid IN (SELECT value FROM json_each(?))", [Self.idList(rows)])
  }

  func latestRenames(to sessionIDs: [String]) throws -> [String: DeliveryRequest] {
    guard !sessionIDs.isEmpty else { return [:] }
    let configs = try select(
      DeliveryRequest.self,
      where: "targetKind = '\(SendTargetKind.piSession.rawValue)' AND mode = '\(DeliveryMode.config.rawValue)' AND targetRef IN (SELECT value FROM json_each(?))",
      [Self.idList(sessionIDs)], orderBy: "createdAt, rowid")
    return Dictionary(grouping: configs) { $0.target.ref ?? "" }.compactMapValues(DeliveryRequest.latestRename(in:))
  }

  func unsettledTalk(to sessionIDs: [String]) throws -> [String: [DeliveryRequest]] {
    guard !sessionIDs.isEmpty else { return [:] }
    let requests = try select(
      DeliveryRequest.self,
      where: """
        targetKind = '\(SendTargetKind.piSession.rawValue)' AND mode = '\(DeliveryMode.send.rawValue)'
          AND status IN ('\(DeliveryStatus.pending.rawValue)', '\(DeliveryStatus.preparing.rawValue)', '\(DeliveryStatus.failed.rawValue)') AND targetRef IN (SELECT value FROM json_each(?))
        """, [Self.idList(sessionIDs)], orderBy: "createdAt, rowid")
    return Dictionary(grouping: requests) { $0.target.ref ?? "" }
  }

  func latestDeliveries(to sessionIDs: [String]) throws -> [String: DeliveryRequest] {
    guard !sessionIDs.isEmpty else { return [:] }
    let requests = try select(
      DeliveryRequest.self,
      where: "targetKind = '\(SendTargetKind.piSession.rawValue)' AND mode IN (\(sqlList(DeliveryMode.toSession))) AND targetRef IN (SELECT value FROM json_each(?))",
      [Self.idList(sessionIDs)], orderBy: "createdAt DESC, rowid DESC")
    var latest: [String: DeliveryRequest] = [:]
    for request in requests {
      if let ref = request.target.ref, latest[ref] == nil { latest[ref] = request }
    }
    return latest
  }

  public func endedSessions(on host: String, since: Date, limit: Int) throws -> [SessionState] {
    try select(
      SessionState.self, where: "state = ? AND hostID = ? AND stateSince >= ?", [WorkState.ended.rawValue, host, since],
      orderBy: "stateSince DESC, id", limit: limit, selection: SessionState.listed)
  }

  public func lastModel(ofSession sessionID: String) throws -> ModelKey? {
    try find(SessionState.self, SessionState.recordID(sessionID: sessionID))?.model?.key
  }

  public func sessionFolders() throws -> [SessionFolder] { try folders(where: Self.hasFolder, []) }

  static let hasFolder = "folder IS NOT NULL AND folder != ''"

  private func folders(where condition: String, _ arguments: [any SQLBindable]) throws -> [SessionFolder] {
    try db.query(
      """
      SELECT hostID, folder, sessionID, projectID, count(*), max(stateSince), \(MacAgents.nameSQL(host: "piSessionStates.hostID"))
      FROM piSessionStates WHERE \(condition) GROUP BY hostID, folder ORDER BY max(stateSince) DESC, count(*) DESC, hostID, folder
      """, arguments
    ) {
      SessionFolder(
        hostID: $0.text(0), folder: $0.text(1), sessionID: $0.text(2), projectID: $0.uuidOrNil(3), count: Int($0.int(4)),
        macName: MacAgents.shownName($0.textOrNil(6)))
    }
  }
}
