import Foundation

public struct MacPresence: Equatable, Sendable {
  public var hostID: String
  public var onlineUntil: Date
  public var bootID: String?
  public var modifiedAt: Date

  public static let renewal: Duration = .seconds(5 * 60)
  public static let lifetime: TimeInterval = 2 * Double(renewal.components.seconds)

  func isOnline(at moment: Date) -> Bool { !saidGoodbye && moment < onlineUntil }

  var saidGoodbye: Bool { onlineUntil <= modifiedAt }

  public static func recordID(host: String) -> UUID { DeterministicID.uuid("mac-presence/\(host)") }
}

/// 每台 Mac 自己写、各端读：在线记录（Mac 在不在、Cue 在不在值班的唯一信号）。
extension MacPresence: Record {
  static let table = Table.macPresence
  static let columns = RecordColumns<MacPresence>(
    .id(\.rowID), .plain("hostID", \.hostID), .plain("onlineUntil", \.onlineUntil), .plain("modifiedAt", \.modifiedAt), .plain("bootID", \.bootID),
  )
  private var rowID: UUID { Self.recordID(host: hostID) }
  init(row: RecordRow<MacPresence>) {
    self.init(hostID: row[\.hostID], onlineUntil: row[\.onlineUntil], bootID: row[\.bootID], modifiedAt: row[\.modifiedAt])
  }
}

extension CueStore {
  @discardableResult
  public func recordMacPresence(host: String, bootID: String? = SystemBoot.id, awake: @Sendable () -> Bool) throws -> UUID {
    try write {
      let now = timing.now()
      let offline = Date(timeIntervalSince1970: (now.timeIntervalSince1970 * 1000).rounded(.down) / 1000)
      let presence = MacPresence(
        hostID: host, onlineUntil: awake() ? now.addingTimeInterval(MacPresence.lifetime) : offline, bootID: bootID, modifiedAt: stamp)
      try upsert(presence, updating: ["onlineUntil", "modifiedAt", "bootID"])
      return MacPresence.recordID(host: host)
    }
  }

  public nonisolated func launchMac(
    host: String, bootID: String? = SystemBoot.id, running: @Sendable (SessionProcess) -> Bool
  ) throws {
    let now = timing.now()
    try queue!.sync {
      try assumeIsolated { store in
        try store.reconcileSessionStates(host: host, bootID: bootID, running: running, at: now)
        try store.write { try store.settleHostedSessions() }
        try store.recordMacPresence(host: host, bootID: bootID) { true }
      }
    }
  }

  public func macOnlineUntil(_ host: String) throws -> Date? {
    guard let presence = try find(MacPresence.self, MacPresence.recordID(host: host)), isOnline(presence) else { return nil }
    return presence.onlineUntil
  }

  public func macOnline(_ host: String) throws -> Bool { try macOnlineUntil(host) != nil }

  public func macKnownOff(_ host: String, at moment: Speech.Moment) throws -> String? {
    guard moment.seesPresence(of: host), try asLastHeard({ try macSaidGoodbye(host) }) else { return nil }
    return try macAgents(on: host).shownName
  }

  /// 不在的几台：睡了、退出了，或断了电、过了租期没有音信
  public func offMacs() throws -> Set<String> { Set(try select(MacPresence.self).filter { !isOnline($0) }.map(\.hostID)) }

  /// 说过再见的（睡了、退出了）
  public func macSaidGoodbye(_ host: String) throws -> Bool {
    try find(MacPresence.self, MacPresence.recordID(host: host)).map { $0.saidGoodbye && !isOnline($0) } == true
  }
}
