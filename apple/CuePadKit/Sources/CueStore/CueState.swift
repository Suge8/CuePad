import CueText
import Foundation

public struct CueState: Equatable, Sendable {
  public var state: Open<WorkState>
  public var hostID: String?
  public var bootID: String?
  public var runtimeUntil: Date?
  public var runtimeState: Open<WorkState> { runtimeUntil == nil ? .unknown("unconfirmed") : state }
  public var detail: String?
  public var step: CueActivity.Touch?
  public var round: UUID?
  public var context: CueContext?
  public var left: [CueLeft]
  public var modifiedAt: Date

  public init(
    state: Open<WorkState>, detail: String? = nil, step: CueActivity.Touch? = nil, round: UUID? = nil, context: CueContext? = nil, left: [CueLeft] = [],
    modifiedAt: Date, hostID: String? = nil, bootID: String? = nil, runtimeUntil: Date? = nil
  ) {
    self.hostID = hostID
    self.bootID = bootID
    self.runtimeUntil = runtimeUntil
    self.left = left
    self.state = state
    self.detail = detail
    self.step = step
    self.round = round
    self.context = context
    self.modifiedAt = modifiedAt
  }

  static let recordID = DeterministicID.uuid("cue-state")
}

public struct CueContext: StoredJSON, Equatable, Sendable {
  public var used: Int

  public static let renewAt = 100_000

  public static func tokens(_ count: Int) -> String {
    count >= 1000 ? "\((Double(count) / 1000).formatted(.number.precision(.fractionLength(0...1))))k" : "\(count)"
  }

  public init(used: Int) {
    self.used = used
  }
}

public enum CueWake: StoredJSON, Equatable, Sendable {
  case enabled
  case message
  case sessionActivity([CueStir])
  case idle
  case schedule([CueFire])
}

public struct CueFire: Codable, Equatable, Sendable {
  public var line: UUID
  public var due: Date

  public init(line: UUID, due: Date) {
    self.line = line
    self.due = due
  }

  public static func late(_ due: Date, at: Date) -> Bool { at.timeIntervalSince(due) > lateAfter }

  private static let lateAfter: TimeInterval = 10 * 60
}

public struct CueStir: Codable, Equatable, Sendable {
  public var kind: CueChange.Kind
  public var session: String?
  public var task: UUID?

  public init(kind: CueChange.Kind, session: String? = nil, task: UUID? = nil) {
    self.kind = kind
    self.session = session
    self.task = task
  }

  public init(_ change: CueChange) {
    self.init(kind: change.kind, session: change.session?.sessionID, task: (change.leaf ?? change.task)?.id)
  }
}

public struct CueLeft: StoredJSON, Hashable, Sendable {
  public var sessionID: String
  public var since: Date

  public init(sessionID: String, since: Date) {
    self.sessionID = sessionID
    self.since = since
  }

  /// 他眼里的那一停（`SessionState.yourStop`）。
  public init(stopOf session: SessionState) {
    self.init(sessionID: session.sessionID, since: session.yourStop.since)
  }

  /// 他眼里那一停还是这一停。同伴问出的一轮出错、被打断、停下来问它的用户时，此刻这一停照常报，问之前那一停也还算：
  /// 他重跑这一轮答完就回到它，Cue 这时改名单（`putLeft` 清掉不再成立的）不能把它清掉。
  public func holds(for session: SessionState) -> Bool {
    session.sessionID == sessionID && [session.yourStop.since, session.askedOver?.since].contains { $0?.stored == since.stored }
  }
}

public struct CueDuty: Equatable, Sendable {
  public var name: String
  public var left: [CueLeft]
  public var tiers: [String: CueTier]

  public init(name: String, left: [CueLeft] = [], tiers: [String: CueTier] = [:]) {
    self.name = name
    self.left = left
    self.tiers = tiers
  }

  public func leftToYou(_ session: SessionState) -> Bool { session.isLeftToYou(left, tiers: tiers) }

  public func tier(of session: SessionState) -> CueTier { CueTier.of(session, chosen: tiers) }
}

/// 此刻在做什么（round 是在跑的那一轮）。
extension CueState: Record {
  static let table = Table.cueState
  static let columns = RecordColumns<CueState>(
    .id(\.rowID), .plain("state", \.state), .encrypted("detail", \.detail), .plain("modifiedAt", \.modifiedAt), .plain("round", \.round),
    .plain("context", \.context), .plain("leftToYou", \.left), .encrypted("step", \.step), .plain("hostID", \.hostID), .plain("bootID", \.bootID),
  )

  private var rowID: UUID { Self.recordID }

  init(row: RecordRow<CueState>) {
    self.init(
      state: row[\.state], detail: row[\.detail], step: row[\.step], round: row[\.round], context: row[\.context], left: row[\.left],
      modifiedAt: row[\.modifiedAt], hostID: row[\.hostID], bootID: row[\.bootID])
  }
}
