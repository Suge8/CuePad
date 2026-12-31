import Foundation

extension CueStore {
  func writeSessionState(
    sessionID: String, hostID: String, bootID: String?, content: SessionSnapshot, catalog: AgentCatalog?, writesCatalog: Bool, notify: AlertKind?
  ) throws {
    try write {
      let now = stamp
      var record = SessionState(content, over: nil, hostID: hostID, bootID: bootID, at: now)
      let stored = try sessionState(sessionID)
      let previous = stored?.state.known
      record.catalogID = catalog?.id
      // 同一停只归一次类：之后它断在哪由 `Recovery` 改（`refault`、`strand`），进程再报这一停的别的变化时不盖回去
      if let stored, record.state == stored.state, record.stateSince.stored == stored.stateSince.stored, let fault = stored.fault {
        (record.fault, record.detail) = (fault, stored.detail)
      } else if record.fault?.kind == .quota, let model = record.model {
        let window = try model.quota(in: accountQuotas(on: hostID))?.binding(at: now, model: model.key.id)
        if let window, window.used(at: now) >= 1 { record.fault?.until = window.resetsAt }
      }
      if writesCatalog, let catalog { try writeCatalog(catalog) }
      let assignments = SessionState.columns.names.dropFirst()
        .filter { $0 != "createdAt" && $0 != "createdForTaskID" && $0 != "calledBy" && $0 != "restoredAt" && $0 != "notify" && !SessionState.recapColumns.contains($0) }
        .map {
          switch $0 {
          case "turnStartedAt", "turnDelivery", "turnByCue", "launchToken": "\($0) = COALESCE(excluded.\($0), piSessionStates.\($0))"
          case "progress": "progress = CASE WHEN excluded.busySince = piSessionStates.busySince OR excluded.fault IS NOT NULL THEN piSessionStates.progress END"
          default: "\($0) = excluded.\($0)"
          }
        }
        .joined(separator: ", ")
      let placeholders = SessionState.columns.names.map { _ in "?" }.joined(separator: ", ")
      try db.run(
        """
        INSERT INTO piSessionStates (\(SessionState.columns.names.joined(separator: ", "))) VALUES (\(placeholders))
        ON CONFLICT(id) DO UPDATE SET \(assignments), wakeConfig = NULL,
          notify = CASE
            WHEN excluded.notify IS NOT NULL THEN excluded.notify
            WHEN piSessionStates.notify IS NOT NULL AND piSessionStates.state = excluded.state THEN piSessionStates.notify
          END
        """, record.bindings)
      // 推不推看写进去之后的这一行：这一轮是谁开的（`servesCaller`）要连同库里留着的开轮投送一起认（`turnDelivery` 缺省时沿用旧值）
      if let notify, var event = try find(SessionState.self, record.id) {
        event.runtimeUntil = now
        if let push = try push(notify, event) {
          try db.run("UPDATE piSessionStates SET notify = ?1, modifiedAt = ?2 WHERE id = ?3", [push.rawValue, now, record.id])
        }
      }
      if let process = content.process {
        try db.run(
          "INSERT OR REPLACE INTO piProcesses (sessionID, pid, startedAt) VALUES (?, ?, ?)", [sessionID, Int64(process.pid), process.startedAt])
      }
      if content.launchToken != nil { try claimLaunchedCards() }
      try concludeCall(of: sessionID, after: stored)
      if let written = try sessionState(sessionID) { try commandOpened(written) }
      try concludeRound(of: sessionID, after: previous)
      try dropUnusedCatalogs(host: hostID)
    }
  }

  /// 记下从 `began`（`busySince`）忙到现在的这一轮做到哪了；写好时它已经停下或换了一轮就不记。停下、换了一轮时，这一句随状态那一笔清掉（`writeSessionState`）
  public func writeProgress(_ line: String, of sessionID: String, began: Date) throws {
    try write {
      try db.run(
        "UPDATE piSessionStates SET progress = ?1, modifiedAt = ?2 WHERE id = ?3 AND busySince = ?4 AND progress IS NOT ?1",
        [line, stamp, SessionState.recordID(sessionID: sessionID), began])
    }
  }

  func loseSessionState(host: String, sessionID: String, bootID: String?, at now: Date) throws {
    try write {
      let stored = try sessionState(sessionID)
      if let stored { try close([stored], boot: bootID, at: now) }
      try concludeRound(of: sessionID, after: stored?.state.known)
      try db.run("DELETE FROM piProcesses WHERE sessionID = ?", [sessionID])
      try dropUnusedCatalogs(host: host)
    }
  }

  /// 与进程退出那一笔（`loseSessionState`）谁先写进库说不准：手上还有一轮的先照样收成被打断、再记结束，叫它来的那次记下的都是被打断。
  func endSessionState(host: String, sessionID: String, bootID: String?, at now: Date, confirming requests: Set<UUID>) throws {
    try write {
      if let running = try sessionState(sessionID) { try close([running], boot: bootID, at: now) }
      let stored = try sessionState(sessionID)
      try db.run(
        "UPDATE piSessionStates SET state = ?, bootID = ?, \(Self.cleared), stateSince = ?, modifiedAt = ? WHERE id = ? AND state != ?",
        [WorkState.ended.rawValue, bootID, now, stamp, SessionState.recordID(sessionID: sessionID), WorkState.ended.rawValue])
      try concludeCall(of: sessionID, after: stored)
      try settleHelpers(of: sessionID)
      try db.run("DELETE FROM piProcesses WHERE sessionID = ?", [sessionID])
      try db.run("""
        UPDATE deliveryRequests SET status = 'succeeded', failure = NULL, completedAt = ?1, modifiedAt = MAX(modifiedAt + 1, ?1)
        WHERE id IN (SELECT value FROM json_each(?2)) AND mode = 'end' AND targetRef = ?3 AND hostID = ?4 AND handledBy = ?4
          AND status IN (\(DeliveryStatus.claimedSQL))
        """, [stamp, Self.idList(requests), sessionID, host])
      try dropUnusedCatalogs(host: host)
    }
  }

  func reconcileSessionStates(host: String, bootID: String?, running: (SessionProcess) -> Bool, at now: Date) throws {
    try write {
      let before = try db.query(
        // `+hostID`：不走 hostID 索引（这台 Mac 的会话几乎就是全部），改走 state 索引只读没收尾的那几条
        "SELECT sessionID, state, bootID, hosted FROM piSessionStates WHERE +hostID = ? AND \(WorkState.outsideSQL(WorkState.closed))", [host]
      ) { row in
        (id: row.text(0), state: WorkState(rawValue: row.text(1)), boot: row.textOrNil(2), hosted: !row.isNull(3) && row.int(3) == 1)
      }
      let processes = try db.query(
        "SELECT p.sessionID, p.pid, p.startedAt FROM piProcesses p JOIN piSessionStates s ON s.sessionID = p.sessionID WHERE s.hostID = ?",
        [host]
      ) { (sessionID: $0.text(0), process: SessionProcess(pid: Int32($0.int(1)), startedAt: $0.int(2))) }
      let recorded = Set(processes.map(\.sessionID))
      let alive = Set(processes.filter { running($0.process) }.map(\.sessionID))
      if !alive.isEmpty {
        try db.run("UPDATE piSessionStates SET bootID = ?, modifiedAt = ? WHERE hostID = ? AND sessionID IN (SELECT value FROM json_each(?))",
                   [bootID, stamp, host, JSONColumn.encode(alive.sorted())])
      }
      let gone = recorded.subtracting(alive).union(before.compactMap { record in
        guard let bootID, record.boot != bootID, !recorded.contains(record.id),
          record.boot != nil || (record.hosted && (record.state == .settled || record.state == .error)) else { return nil }
        return record.id
      })
      guard !gone.isEmpty else { return }
      let closing = try gone.compactMap(sessionState)
      try close(closing, boot: bootID, at: now)
      for record in before where gone.contains(record.id) { try concludeRound(of: record.id, after: record.state) }
      try db.run("DELETE FROM piProcesses WHERE sessionID IN (SELECT value FROM json_each(?))", [JSONColumn.encode(gone.sorted())])
      try dropUnusedCatalogs(host: host)
    }
  }

  /// 进程没了的会话收尾。手上有活的（在跑、在等回答、子代理在跑，或一句话已交给它、还没开工）是做到一半被打断；
  /// 没活的托管会话照旧歇着，停下的时刻不变。
  private func close(_ sessions: [SessionState], boot: String?, at now: Date) throws {
    let holding = JSONColumn.encode(try sessions.filter(holdsTurn).map(\.sessionID).sorted())
    let hadWork = """
      (state IN (\(WorkState.pendingWorkSQL)) OR sessionID IN (SELECT value FROM json_each(?4))
        OR EXISTS (SELECT 1 FROM json_each(subagents) WHERE json_extract(value, '$.state') = '\(SubagentPhase.running.rawValue)'))
      """
    let failed = "(hosted = 1 AND state = '\(WorkState.error.rawValue)' AND NOT \(hadWork))"
    let kept = "((state = '\(WorkState.settled.rawValue)' AND NOT \(hadWork)) OR \(failed))"
    try db.run(
      """
      UPDATE piSessionStates SET stateSince = CASE WHEN \(kept) THEN stateSince ELSE ?1 END,
        state = CASE WHEN \(hadWork) THEN '\(WorkState.interrupted.rawValue)' WHEN \(failed) THEN state
          WHEN hosted = 1 THEN '\(WorkState.settled.rawValue)' ELSE '\(WorkState.ended.rawValue)' END,
        bootID = ?2, \(Self.cleared), detail = CASE WHEN \(failed) THEN detail END, fault = CASE WHEN \(failed) THEN fault END, modifiedAt = ?3
      WHERE \(WorkState.outsideSQL(WorkState.closed)) AND sessionID IN (SELECT value FROM json_each(?5))
      """, [now, boot, stamp, holding, JSONColumn.encode(sessions.map(\.sessionID).sorted())])
    for stored in sessions { try concludeCall(of: stored.sessionID, after: stored) }
  }

  private static let cleared = "detail = NULL, question = NULL, notify = NULL, busySince = NULL, progress = NULL, subagents = NULL, fault = NULL"

  func deleteUnindexedHostedStates(host: String, agent: AgentKind, except live: Set<String>) throws {
    let arguments: [any SQLBindable] = [host, agent.rawValue, JSONColumn.encode(live.sorted())]
    try write {
      try db.run(
        """
        DELETE FROM piSessionStates WHERE +hostID = ? AND agent = ? AND hosted = 1 AND \(WorkState.outsideSQL([.ended]))
          AND sessionID NOT IN (SELECT id FROM piSessions) AND sessionID NOT IN (SELECT value FROM json_each(?))
        """,
        arguments)
      try dropUnusedCatalogs(host: host)
    }
  }

  func deleteSessionState(host: String, sessionID: String) throws {
    try write {
      try cutCallsInTransaction(to: sessionID)
      try db.run("DELETE FROM piSessionStates WHERE id = ?", [SessionState.recordID(sessionID: sessionID)])
      try db.run("DELETE FROM piProcesses WHERE sessionID = ?", [sessionID])
      try dropUnusedCatalogs(host: host)
    }
  }
}

extension CueStore {
  public func process(of sessionID: String) throws -> SessionProcess? {
    try db.first("SELECT pid, startedAt FROM piProcesses WHERE sessionID = ?", [sessionID]) { SessionProcess(pid: Int32($0.int(0)), startedAt: $0.int(1)) }
  }
}

/// pid 加启动时刻（微秒）——pid 会被复用，启动时刻对上才是同一个进程。只记在本机表 `piProcesses`，不同步。
public struct SessionProcess: Equatable, Sendable {
  public var pid: Int32
  public var startedAt: Int64

  public init(pid: Int32, startedAt: Int64) {
    self.pid = pid
    self.startedAt = startedAt
  }

  public var startDate: Date { Date(timeIntervalSince1970: TimeInterval(startedAt) / 1_000_000) }

  #if os(macOS)
  public static func running(pid: Int32) -> SessionProcess? {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
    let start = info.kp_proc.p_un.__p_starttime
    return SessionProcess(pid: pid, startedAt: Int64(start.tv_sec) * 1_000_000 + Int64(start.tv_usec))
  }

  public var isRunning: Bool { Self.running(pid: pid) == self }
  #endif
}

extension SessionState {
  public init(_ content: SessionSnapshot, over stored: SessionState?, hostID: String, bootID: String?, at now: Date) {
    self = stored ?? SessionState(
      id: SessionState.recordID(sessionID: content.sessionID), sessionID: content.sessionID, hostID: hostID, title: "", projectID: nil,
      state: .known(content.state), detail: nil, folder: nil, lastPrompt: nil, lastReply: nil, question: nil, notify: nil,
      stateSince: now, busySince: nil, createdAt: now, modifiedAt: now)
    self.hostID = hostID
    title = content.title
    projectID = content.projectID
    state = .known(content.state)
    detail = content.detail
    folder = content.folder
    question = content.question
    stateSince = content.times.stateSince
    busySince = content.times.busySince
    launchToken = content.launchToken
    hosted = content.hosted
    subagents = content.subagents
    model = content.modelState.model
    thinking = content.modelState.thinking
    fast = content.modelState.fast
    context = content.context
    agent = .known(content.agent)
    turnStartedAt = content.turnStartedAt ?? stored?.turnStartedAt
    turnOpener = content.turnOpener ?? stored?.turnOpener
    fault = content.fault
    self.bootID = bootID
  }

  public func connected() -> SessionState {
    var state = self
    state.runtimeUntil = .distantFuture
    return state
  }
}

public struct SessionSnapshot: Paced {
  public let sessionID: String
  public var state: WorkState
  public var detail: String?
  public var title = ""
  public var directory: String?
  public var projectID: UUID?
  public var question: Question?
  public var fault: Fault?
  public var times: SessionTimes
  public var turnStartedAt: Date?
  public var turnOpener: TurnOpener?
  public var launchToken: String?
  public var hosted = false
  public var subagents: [SubagentState] = []
  public var modelState = ModelState()
  public var context: ContextUsage?
  public var commands: [SlashCommand] = []
  public var agent = AgentKind.pi
  public var process: SessionProcess?

  public init(sessionID: String, state: WorkState, times: SessionTimes) {
    self.sessionID = sessionID
    self.state = state
    self.times = times
  }

  mutating func keepingUnknown(from previous: SessionSnapshot) {
    turnStartedAt = turnStartedAt ?? previous.turnStartedAt
    turnOpener = turnOpener ?? previous.turnOpener
    launchToken = launchToken ?? previous.launchToken
    context = context ?? previous.context
    projectID = projectID ?? previous.projectID
  }

  var folder: String? { directory.flatMap(CueStore.folderName(ofWorkingDirectory:)) }
  var isWorking: Bool { state.isWorking }

  func catalog(host: String, at now: Date) -> AgentCatalog? {
    guard !modelState.models.isEmpty || !commands.isEmpty else { return nil }
    return AgentCatalog(host: host, models: modelState.models, commands: commands, at: now)
  }

  func catalogDiffers(from written: SessionSnapshot?) -> Bool {
    written.map { $0.modelState.models != modelState.models || $0.commands != commands } ?? true
  }

  var steady: SessionSnapshot {
    var steady = self
    steady.state = .settled
    steady.detail = nil
    steady.launchToken = nil
    steady.context = nil
    steady.turnStartedAt = nil
    steady.subagents = subagents.map(\.shape)
    return steady
  }
}
