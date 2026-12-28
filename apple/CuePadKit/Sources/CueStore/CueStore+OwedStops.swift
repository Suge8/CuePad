import Foundation

/// 归 Cue 的会话停下来，就得有个去处：Cue 办了，或留给他。欠着的叫醒 Cue（`cueChanges`）；那一轮做完还欠着的，替它留给他（`leaveUnattended`）。
/// 欠不欠只看库里此刻的事实，不记 Cue 处理过哪些：哪一轮没成、中间插进什么、CuePad 重启，都不会漏掉一停，也不会把有了去处的再算一遍。
extension CueStore {
  /// 这几条会话里欠着的：停在 Cue 这边（`CueDuty`；他开的那一轮要等他一阵没接，`lapse`），没留给他，没有话正送过去，没人要它结束，它的事也没收尾。
  /// 歇下的等最后一轮的回答读到才算（`SessionState.answered`）：状态由 Agent 报，问答由 Mac 读会话文件写，两路先后不定
  /// （Claude Code 的轮末标记写在报歇下的钩子之后）。
  func owedStops(_ sessions: [SessionState], at now: Date) throws -> [SessionState] {
    let duty = try cueAssignment()
    let stopped = try sessions.filter { session in
      try session.state.known?.isStopped == true && (session.state != .known(.settled) || session.answered)
        && (duty.covers(session) || duty.lapse(of: session).map { $0 <= now } == true) && !duty.left.contains { $0.holds(for: session) } && !talking(to: session) && !ending(session.sessionID, explicitly: true)
    }
    guard !stopped.isEmpty else { return [] }
    let wrapped = Set(try wrappedUp(stopped)), takenBack = try takenBack(among: stopped), enabled = try cueProfile()?.enabledAt ?? .distantPast
    return stopped.filter { session in
      guard !wrapped.contains(session.sessionID) else { return false }
      // 停在一问上的只有它能答；别的停，上岗前就停着、之后也没再交给它的不叫醒它，它收回了的也不叫
      if session.state == .known(.waitingForUser) { return true }
      return max(session.stateSince, duty.tiers[session.sessionID]?.at ?? .distantPast) > enabled && takenBack[session.sessionID].map { $0 < session.stateSince } != false
    }
  }

  /// 这一停到此刻还欠着，就替 Cue 留给他。
  public func leaveUnattended(_ stop: CueStop) throws -> SessionState? {
    try write {
      guard let session = try sessionState(stop.session), session.stop == stop, try !owedStops([session], at: stamp).isEmpty else { return nil }
      try putLeft([session])
      return session
    }
  }

  /// 它的事在这一轮开始之后收了（做完、归档、删掉），手上也没有别的：这一停只是那件事的尾声，随后休眠，留给他会把做完的重开。
  /// 停在一问上的不算：收了也得有人答，没人答它就一直停着。
  func wrappedUp(_ sessions: [SessionState]) throws -> [String] {
    try db.query(
      """
      SELECT s.sessionID FROM piSessionStates s WHERE s.sessionID IN (SELECT value FROM json_each(?)) AND s.state != '\(WorkState.waitingForUser.rawValue)'
        AND NOT EXISTS (SELECT 1 FROM cards WHERE piSessionID = s.sessionID AND \(Self.taskOpen))
        AND EXISTS (SELECT 1 FROM cards WHERE piSessionID = s.sessionID AND todoAt IS NOT NULL
          AND MAX(COALESCE(completedAt, 0), COALESCE(archivedAt, 0), COALESCE(deletedAt, 0)) >= COALESCE(s.turnStartedAt, s.stateSince))
      """, [JSONColumn.encode(sessions.map(\.sessionID))]) { $0.text(0) }
  }

  /// 每条会话最近一次被 Cue 收回是什么时候。
  private func takenBack(among sessions: [SessionState]) throws -> [String: Date] {
    let rows = try db.query(
      "SELECT subject, modifiedAt FROM marks WHERE kind = '\(Mark.takenBackKind)' AND subject IN (SELECT value FROM json_each(?))",
      [JSONColumn.encode(sessions.map(\.sessionID))]) { ($0.text(0), $0.date(1)) }
    return Dictionary(uniqueKeysWithValues: rows)
  }

  /// 他手里的停里最早哪一刻轮到 Cue（`CueDuty.lapse`）：到点由值班自己醒来看，库里没有别的动静。
  public func nextCueLapse(after now: Date) throws -> Date? {
    let duty = try cueAssignment()
    return try select(SessionState.self, where: "turnByCue = 0 AND stateSince > ?", [now - CueDuty.patience]).compactMap(duty.lapse).min()
  }
}
