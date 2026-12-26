import Foundation
#if os(macOS)
import Darwin
#endif

public enum SystemBoot {
  public static let id: String? = {
    #if os(macOS)
    var size = 0
    guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0 else { return nil }
    var bytes = [CChar](repeating: 0, count: size)
    guard sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0 else { return nil }
    return String(decoding: bytes.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    #else
    return nil
    #endif
  }()
}

extension SessionState {
  public var runtimeSubagents: [SubagentState] {
    guard runtimeUntil == nil else { return subagents }
    return subagents.map { agent in
      var agent = agent
      if agent.isRunning || agent.phase == .known(.review) { agent.phase = .unknown("unconfirmed") }
      return agent
    }
  }
}

extension CueStore {
  public func runtimeIsConfirmed(_ session: SessionState, at now: Date? = nil) throws -> Bool {
    try runtimeDeadline(session, presences: runtimePresences(), at: now ?? stamp) != nil
  }

  private func runtimePresences() throws -> [String: MacPresence] {
    Dictionary(try select(MacPresence.self).map { ($0.hostID, $0) }, uniquingKeysWith: { _, last in last })
  }

  private func runtimeDeadline(_ session: SessionState, presences: [String: MacPresence], at now: Date) -> Date? {
    guard session.state != .known(.ended), session.state != .known(.interrupted),
      let boot = session.bootID, let presence = presences[session.hostID], presence.bootID == boot,
      presence.isOnline(at: now) else { return nil }
    expire(at: presence.onlineUntil)
    return presence.onlineUntil
  }

  public func runtimeDeadlines() throws -> [Date] {
    let sessions = try runtimeProjection(db.query(
      "SELECT \(SessionState.selection) FROM piSessionStates WHERE \(WorkState.outsideSQL(WorkState.closed))"
    ) { SessionState(row: $0) })
    return Set(sessions.compactMap(\.runtimeUntil) + [try cueState()?.runtimeUntil].compactMap { $0 }).sorted()
  }

  func runtimeProjection(_ state: CueState) throws -> CueState {
    var state = state
    state.runtimeUntil = nil
    guard let host = state.hostID, host == (try cueProfile()?.activeHost), let boot = state.bootID,
      let presence = try runtimePresences()[host], presence.bootID == boot, presence.isOnline(at: timing.now()) else { return state }
    expire(at: presence.onlineUntil)
    state.runtimeUntil = presence.onlineUntil
    return state
  }

  func runtimeProjection(_ sessions: [SessionState]) throws -> [SessionState] {
    guard !sessions.isEmpty else { return [] }
    let presences = try runtimePresences(), now = timing.now(), remoteOff = try remoteOffHosts()
    let opened = try deliveryOrigins(among: sessions.compactMap { $0.calledBy == nil ? nil : $0.turnOpener?.delivery })
    let heard = try lastHeard(sessions)
    var names: [String: String]?
    return try sessions.map { session in
      var session = session
      session.servesCaller = session.turnOpener.flatMap { opened[$0.delivery]?.caller } != nil
      if remoteOff.contains(session.hostID) {
        if names == nil { names = try macNames() }
        session.remoteOffMac = MacAgents.shownName(names?[session.hostID])
      }
      session.runtimeUntil = runtimeDeadline(session, presences: presences, at: now)
      if session.runtimeUntil == nil, session.state != .known(.ended), presences[session.hostID]?.isOnline(at: now) != true {
        if names == nil { names = try macNames() }
        session.offlineMac = MacAgents.shownName(names?[session.hostID])
      }
      session.quietSince = quietSince(session, heard: heard[session.id], at: now)
      return session
    }
  }

  /// 自己在跑的几条（等子代理的看子代理，`stallsAt`）最近一次有动静的时刻：这一轮的最后一步（`Tools.heardAt`），一步都还没有时是这一行最近一次写下。
  /// 不登记读过这两列：它们每一步都变，登记了列表与看板每一步都醒。不会因此看漏：有了动静，状态与在做什么也跟着变，那时重读；一直没有，到点重读（`quietSince`）。
  private func lastHeard(_ sessions: [SessionState]) throws -> [UUID: Date] {
    let running = sessions.filter { [.known(.thinking), .known(.tool), .known(.compacting)].contains($0.state) }
    guard !running.isEmpty else { return [:] }
    return Dictionary(uniqueKeysWithValues: try db.untracked(.piSessionStates) {
      try db.query(
        "SELECT id, COALESCE(json_extract(pendingTools, '$.heardAt') * 1000, modifiedAt) FROM piSessionStates WHERE id IN (SELECT value FROM json_each(?))",
        [Self.idList(running.map(\.id))]) { ($0.uuid(0), $0.date(1)) }
    })
  }

  /// 从它在干活的那一刻（`stateSince`）往后数：停着等他的时候没有动静，那一段不算。
  private func quietSince(_ session: SessionState, heard: Date?, at now: Date) -> Date? {
    let inside = session.subagents.filter(\.isRunning).compactMap(\.progressAt).max() ?? .distantPast
    guard session.runtimeUntil != nil, let stalls = heard.map({ max($0, inside, session.stateSince) + SessionState.stallAfter }) ?? session.stallsAt else { return nil }
    guard stalls <= now else {
      expire(at: stalls)
      return nil
    }
    return stalls - SessionState.stallAfter
  }

  private func macNames() throws -> [String: String] {
    Dictionary(try db.query("SELECT hostID, name FROM macAgents WHERE name IS NOT NULL") { ($0.text(0), $0.text(1)) }) { first, _ in first }
  }

  func select(
    _ type: SessionState.Type, where condition: String = "1", _ arguments: [any SQLBindable] = [],
    orderBy: String = "rowid", limit: Int = -1, offset: Int = 0, selection: String = SessionState.selection
  ) throws -> [SessionState] {
    try runtimeProjection(db.query(
      "SELECT \(selection) FROM piSessionStates WHERE \(condition) ORDER BY \(orderBy) LIMIT ? OFFSET ?",
      arguments + [limit, offset]) { SessionState(row: $0) })
  }

  func find(_ type: SessionState.Type, _ id: any SQLBindable) throws -> SessionState? {
    try select(type, where: "id = ?", [id]).first
  }
}
