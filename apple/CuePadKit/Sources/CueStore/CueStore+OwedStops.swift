import Foundation

/// 停着的会话里 Cue 这会儿要看的一条。
struct CueOwed {
  /// 要它给去处的这一停。空着的是这一停归他，只把停下前问过 Cue 的话告诉它
  var stop: CueStop?
  var arrival: CueArrival?
  var heard: [CueHeard]
}

/// 归 Cue 的、问了 Cue 的会话停下来，就得有个去处：Cue 办了、让它等着别的会话，或留给他。欠着的叫醒 Cue（`cueChanges`）；那一轮做完还欠着的，替它留给他（`leaveUnattended`）。
/// 欠不欠只看库里此刻的事实，不记 Cue 处理过哪些：哪一轮没成、中间插进什么、CuePad 重启，都不会漏掉一停，也不会把有了去处的再算一遍。
extension CueStore {
  /// 这几条会话里欠着的：轮到了 Cue、没留给他（`CueDuty.owes`），问了它在等回话，或它等的那条停下了（`arrival`，这一停归他的也要 Cue 接上）；
  /// 没有话正送过去，没人要它结束，它的事也没收尾。问过 Cue、之后他又对它说了话的，这一停归他，问的话照样告诉 Cue。
  /// 歇下的等最后一轮的回答读到才算（`SessionState.answered`）：状态由 Agent 报，问答由 Mac 读会话文件写，两路先后不定
  /// （Claude Code 的轮末标记写在报歇下的钩子之后）。
  func owed(_ sessions: [SessionState], at now: Date) throws -> [String: CueOwed] {
    let duty = try cueAssignment(), enabled = try cueProfile()?.enabledAt ?? .distantPast
    var owed: [String: CueOwed] = [:]
    for session in sessions where session.state.known?.isStopped == true && (session.state != .known(.settled) || session.answered) {
      let heard = duty.asks[session.sessionID] ?? [], relays = session.state == .known(.settled) && !duty.stoppedByYou(session)
      let arrival = try relays ? duty.waiting(session).flatMap(arrival) : nil
      // 停在一问上的、问了它的只有它能答；别的停，上岗前就停着、之后也没再交给它的不叫醒它，它收回了的也不叫
      let its = duty.owes(session, at: now) && (session.state == .known(.waitingForUser) || duty.wait(of: session) == .cue
        || max(session.stateSince, duty.tiers[session.sessionID]?.at ?? .distantPast) > enabled && !duty.tookBack(session))
      guard its || arrival != nil || relays && !heard.isEmpty, try !talking(to: session), try !ending(session.sessionID, explicitly: true) else { continue }
      owed[session.sessionID] = CueOwed(stop: its || arrival != nil ? session.stop(after: arrival) : nil, arrival: arrival, heard: heard)
    }
    if !owed.isEmpty { for id in try wrappedUp(Array(owed.keys)) { owed[id] = nil } }
    return owed
  }

  /// 这一停到此刻还欠着，就替 Cue 留给他。
  public func leaveUnattended(_ stop: CueStop) throws -> SessionState? {
    try write {
      guard let session = try sessionState(stop.session), try owed([session], at: stamp)[stop.session]?.stop == stop else { return nil }
      try leave(session, waiting: stop.arrived == nil)
      return session
    }
  }

  /// 它的事在这一轮开始之后收了（做完、归档、删掉），手上也没有别的：这一停只是那件事的尾声，随后休眠，留给他会把做完的重开。
  /// 停在一问上的不算：收了也得有人答，没人答它就一直停着。
  func wrappedUp(_ sessions: [String]) throws -> [String] {
    try db.query(
      """
      SELECT s.sessionID FROM piSessionStates s WHERE s.sessionID IN (SELECT value FROM json_each(?)) AND s.state != '\(WorkState.waitingForUser.rawValue)'
        AND NOT EXISTS (SELECT 1 FROM cards WHERE piSessionID = s.sessionID AND \(Self.taskOpen))
        AND EXISTS (SELECT 1 FROM cards WHERE piSessionID = s.sessionID AND todoAt IS NOT NULL
          AND MAX(COALESCE(completedAt, 0), COALESCE(archivedAt, 0), COALESCE(deletedAt, 0)) >= COALESCE(s.turnStartedAt, s.stateSince))
      """, [JSONColumn.encode(sessions)]) { $0.text(0) }
  }

  /// 他手里的停里最早哪一刻轮到 Cue：到点由值班自己醒来看，库里没有别的动静。
  public func nextCueTurn(after now: Date) throws -> Date? {
    let duty = try cueAssignment()
    return try select(SessionState.self, where: "turnByCue = 0 AND stateSince > ?", [now - CueDuty.patience])
      .filter { !duty.leftByCue($0) }.compactMap(duty.turn).filter { $0 > now }.min()
  }
}
