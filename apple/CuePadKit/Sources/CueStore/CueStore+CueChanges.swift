import CueText
import Foundation

extension CueStore {
  public func lastWrite() throws -> Int { try db.first("SELECT seq FROM writeCounter") { Int($0.int(0)) } ?? 0 }

  public func cueChanges(after marks: CueMarks, at now: Date? = nil) throws -> CueChanges {
    let now = now ?? stamp
    let tasks = try topTasks(where: "(t.completedAt IS NULL OR t.writeSeq > ?) AND \(Self.hasSession)", [marks.writes])
    var changes: [CueChange] = []
    var told = CueMarks(try lastWrite(), stalls: try stillRunning(marks.stalls))
    let leaves = try tasks.flatMap { task in try leaves(of: task).map { (task: task, leaf: $0) } }
    var sessions = try sessionStates(leaves.compactMap(\.leaf.piSessionID))
    for session in try select(SessionState.self, where: Self.awakeWithoutTask("piSessionStates"), orderBy: "stateSince DESC, id") {
      sessions[session.sessionID] = session
    }
    let owners = try sessionOwners(Array(sessions.keys))
    let cardSeqs = try writeSeqs(of: .cards, "id", (leaves.map(\.leaf.id) + tasks.map(\.id)).map { $0.uuidString.lowercased() })
    let sessionSeqs = try writeSeqs(of: .piSessionStates, "sessionID", Array(sessions.keys)).merging(try tierSeqs(), uniquingKeysWith: max)
    let duty = try cueAssignment()
    func seq(_ card: Card) -> Int { cardSeqs[card.id.uuidString.lowercased()] ?? 0 }
    func stall(_ session: SessionState, seq: Int, task: Card?, leaf: Card?) throws {
      guard let at = session.stallsAt, at <= now, duty.covers(session), try wrappedUp([session.sessionID]).isEmpty else { return }
      let running = session.subagents.filter(\.isRunning).map { $0.action.isEmpty ? $0.name : "\($0.name)：\($0.action)" }
      let stalled = CueChange(
        kind: .stalled, task: task, leaf: leaf, session: session, at: at, seq: seq, detail: running.joined(separator: "；"), recap: session.recap,
        tier: duty.tier(of: session))
      guard !marks.includes(stalled) else { return }
      changes.append(stalled)
      told.stalls[session.sessionID] = at
    }
    for (task, leaf) in leaves where leaf.id != task.id && task.completedAt == nil {
      guard let at = leaf.completedAt else { continue }
      let done = CueChange(kind: .done, task: task, leaf: leaf, at: at, seq: seq(leaf), recap: leaf.piSessionID.flatMap { sessions[$0] }?.recap)
      if !marks.includes(done) { changes.append(done) }
    }
    let owed = try owed(Array(sessions.values), at: now)
    for session in sessions.values.sorted(by: { $0.sessionID < $1.sessionID }) {
      guard let written = sessionSeqs[session.sessionID] else { continue }
      let owner = owners[session.sessionID]
      try stall(session, seq: written, task: owner?.task, leaf: owner?.leaf)
      guard let owed = owed[session.sessionID] else { continue }
      // 等的那条停下才叫醒 Cue：新不新看那条
      let awaited = if case .stopped(let other)? = owed.arrival { try writeSeqs(of: .piSessionStates, "sessionID", [other.sessionID])[other.sessionID] } else { Int?.none }
      changes.append(stopped(session, owed, seq: max(written, awaited ?? 0), task: owner?.task, leaf: owner?.leaf, duty))
    }
    let failed = try selectWritten(
      DeliveryRequest.self, where: "origin = '\(DeliveryOrigin.cue.rawValue)' AND status = '\(DeliveryStatus.failed.rawValue)' AND cueToldAt IS NULL AND writeSeq > ?",
      [marks.writes], orderBy: "writeSeq")
    for (request, written) in failed {
      let pairs = try request.cardID.map(failedLeaf)
        ?? request.target.ref.flatMap { ref in sessions[ref].map { _ in [(task: owners[ref]?.task, leaf: owners[ref]?.leaf)] } } ?? []
      let at = request.resultReceivedAt ?? request.completedAt ?? request.createdAt
      let spoken = request.mode.known.map(DeliveryMode.toSession.contains) == true
      let reason = request.failure ?? DeliveryRequest.unexplainedFailure
      let session = try request.target.ref.flatMap(sessionState)
      for pair in pairs {
        changes.append(CueChange(
          kind: spoken ? .undelivered : .failed, task: pair.task, leaf: pair.leaf, session: session, at: at, seq: written,
          detail: spoken ? reason : "\(Self.action(request.mode))：\(reason)", recap: session?.recap, request: request.id))
      }
    }
    changes += try cueTold(duty)
    return CueChanges(changes: changes.sorted { $0.at < $1.at }, told: told)
  }

  /// 报过的停住，子代理还在跑就一直记着：主会话被叫去干别的、又回来等，停住的仍是那一次。
  private func stillRunning(_ stalls: [String: Date]) throws -> [String: Date] {
    let sessions = try sessionStates(Array(stalls.keys))
    return stalls.filter { sessions[$0.key]?.subagents.contains(where: \.isRunning) == true }
  }

  public func nextCueStall(after now: Date) throws -> Date? { try cueStalls().values.filter { $0 > now }.min() }

  /// 归 Cue 管的会话，等着的子代理都没动静的话，何时算停住。进展不打写入序号，较活跃的那个做完、这个时刻提前了，值班靠它才知道要重排。
  public func cueStalls() throws -> [String: Date] {
    let duty = try cueAssignment()
    return Dictionary(uniqueKeysWithValues: try select(SessionState.self, where: "state = ?", [WorkState.delegating.rawValue]).compactMap { session in
      guard let at = session.stallsAt, let until = session.runtimeUntil, at < until, duty.covers(session) else { return nil }
      return (session.sessionID, at)
    })
  }

  private func stopped(_ session: SessionState, _ owed: CueOwed, seq: Int, task: Card?, leaf: Card?, _ duty: CueDuty) -> CueChange {
    let (kind, detail): (CueChange.Kind, String?) =
      switch session.state.known {
      case .waitingForUser: (.waitingForUser, session.question?.text ?? session.detail)
      case .error: (.failed, session.detail)
      default: (owed.stop == nil || duty.wait(of: session) == .cue ? .asked : .settled, nil)
      }
    return CueChange(
      kind: kind, task: task, leaf: leaf, session: session, at: session.stateSince, seq: seq,
      detail: detail, recap: session.recap, interrupted: session.state == .known(.interrupted), tier: duty.tier(of: session), stop: owed.stop,
      heard: owed.heard, arrival: owed.arrival)
  }

  private func tierSeqs() throws -> [String: Int] {
    Dictionary(
      try db.query("SELECT subject, MAX(writeSeq) FROM marks WHERE kind LIKE '\(Mark.tierPrefix)%' GROUP BY subject") {
        ($0.text(0), Int($0.int(1)))
      }, uniquingKeysWith: max)
  }

  private func failedLeaf(_ card: UUID) throws -> [(task: Card?, leaf: Card?)] {
    guard let leaf = try find(Card.self, card), leaf.deletedAt == nil, leaf.isTask,
      let task = try find(Card.self, try topTask(of: leaf.id)), task.deletedAt == nil
    else { return [] }
    return [(task, leaf)]
  }

  public func sessionState(_ sessionID: String) throws -> SessionState? {
    try find(SessionState.self, SessionState.recordID(sessionID: sessionID))
  }

  private static func action(_ mode: Open<DeliveryMode>) -> String {
    switch mode.known {
    case .start: "开工"
    case .config: "更换模型"
    case .stop: "停下"
    case .end: "结束"
    default: mode.rawValue
    }
  }

  public func markCueTold(_ requests: [UUID]) throws {
    guard !requests.isEmpty else { return }
    try write {
      try db.run(
        "UPDATE deliveryRequests SET cueToldAt = ? WHERE id IN (SELECT value FROM json_each(?)) AND status = '\(DeliveryStatus.failed.rawValue)'",
        [stamp, Self.idList(requests)])
    }
  }

  func latestSession(of task: UUID) throws -> SessionState? {
    try select(
      SessionState.self,
      where: "sessionID IN (SELECT piSessionID FROM cards WHERE (id = ?1 OR parentID = ?1) AND todoAt IS NOT NULL AND piSessionID IS NOT NULL)",
      [task], orderBy: "stateSince DESC, id", limit: 1
    ).first
  }

  private func writeSeqs(of table: Table, _ key: String, _ keys: [String]) throws -> [String: Int] {
    guard !keys.isEmpty else { return [:] }
    return Dictionary(
      try db.query(
        "SELECT \(key), MAX(writeSeq) FROM \(table.rawValue) WHERE \(key) IN (SELECT value FROM json_each(?)) GROUP BY \(key)", [JSONColumn.encode(keys)]
      ) { ($0.text(0), Int($0.int(1))) },
      uniquingKeysWith: { first, _ in first })
  }

  func selectWritten<R: Record>(
    _ type: R.Type, where condition: String, _ arguments: [any SQLBindable], orderBy: String
  ) throws -> [(R, Int)] {
    try db.untracked(.syncRecords) {
      try db.query(
        "SELECT \(R.selection), writeSeq FROM \(R.table.rawValue) WHERE \(condition) ORDER BY \(orderBy)", arguments
      ) { (R(row: $0), Int($0.int($0.index(of: "writeSeq")!))) }
    }
  }
}
