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

  /// 这条会话此刻的那一停。
  public init(stopOf session: SessionState) {
    self.init(sessionID: session.sessionID, since: session.stateSince)
  }

  /// 那一停还是这一停：Cue 改名单（`putLeft` 清掉不再成立的）、收尾替他留下（`leaveUnattended`）都按它认。
  public func holds(for session: SessionState) -> Bool {
    session.sessionID == sessionID && session.stateSince.stored == since.stored
  }
}

/// 停下来的会话归谁，只问这里：归 Cue、留给了他，或本来就是他的。没启用 Cue 时没有这一份（`CueStore.cueDuty`）。
public struct CueDuty: Equatable, Sendable {
  /// Cue 此刻接不接得了活：它的 Mac 睡着、关了是 `asleep`，起不来是 `down`。
  /// 停下的那一停归谁不随它变（等他的不会因为 Mac 合盖就不等了）；只管一问来得及不来得及由 Cue 答（`answers`）、新停下的有没有人接着管（`CueStore.push`）。
  public enum Shift: Equatable, Sendable { case on, asleep, down }

  public var name: String
  public var left: [CueLeft]
  public var tiers: [String: TierChoice]
  /// 他叫停过的活，按会话列着开活的那句（`Mark.stopped`）。
  public var stops: [String: Set<UUID?>]
  /// Cue 最近一次收回留给他回的是什么时候（`Mark.takenBack`）
  public var takenBack: [String: Date]
  /// 值班的那台 Mac
  public var host: String?
  public var shift: Shift

  public init(
    name: String, left: [CueLeft] = [], tiers: [String: TierChoice] = [:], stops: [String: Set<UUID?>] = [:], takenBack: [String: Date] = [:],
    host: String? = nil, shift: Shift = .on
  ) {
    self.name = name
    self.left = left
    self.tiers = tiers
    self.stops = stops
    self.takenBack = takenBack
    self.host = host
    self.shift = shift
  }

  public func tier(of session: SessionState) -> CueTier { tiers[session.sessionID]?.tier ?? .yours }

  /// 一停下就归 Cue：交给了它，也不是他自己在聊的那一轮。
  func covers(_ session: SessionState) -> Bool { handedOver(session) && !yourRound(session) }

  /// 他交给了 Cue：没叫停，档位也管此刻这一停。
  private func handedOver(_ session: SessionState) -> Bool {
    guard !stoppedByYou(session) else { return false }
    return switch tier(of: session) {
    case .yours: false
    case .push: session.state != .known(.waitingForUser)
    case .full: true
    }
  }

  /// 他亲口开的那一轮先归他：在跑时 Cue 插不进话（`checkCueCanSpeak`），做完了、在问的他等着看。
  /// 出错、被打断不用他拿主意；开了这一轮之后他又选过档，是连它一起交了出去。
  private func yourRound(_ session: SessionState) -> Bool {
    guard session.turnOpener?.cue == false else { return false }
    return switch session.state.known {
    case .error, .interrupted: false
    case .settled, .waitingForUser: tiers[session.sessionID].map { $0.at <= session.turnStartedAt ?? session.stateSince } ?? true
    default: true
    }
  }

  /// 他开的那一轮停下后这么久他没接，交给了 Cue 的就轮到它。
  static let patience: TimeInterval = 15 * 60

  /// 这一停哪一刻起轮到 Cue：归它的当场就是，他自己在聊的那一轮先等他一阵；轮不到的是 nil。
  /// 当场的不拿停下那一刻与钟比：会话那台的钟快一点，就成了还没停下，两头都不管它。
  func turn(of session: SessionState) -> Date? {
    guard session.state.known?.isStopped == true, handedOver(session) else { return nil }
    return yourRound(session) ? session.stateSince + Self.patience : .distantPast
  }

  /// 轮到 Cue 了没有：它问的由 Cue 答，得先轮到它。
  func reaches(_ session: SessionState, at now: Date) -> Bool { turn(of: session).map { $0 <= now } == true }

  /// 轮到了 Cue，它还没留给他：叫醒它的就是这些。
  public func owes(_ session: SessionState, at now: Date) -> Bool { reaches(session, at: now) && !leftByCue(session) }

  func leftByCue(_ session: SessionState) -> Bool { left.contains { $0.holds(for: session) } }

  /// Cue 说过这一停不用他回。
  func tookBack(_ session: SessionState) -> Bool { takenBack[session.sessionID].map { $0 >= session.stateSince } == true }

  /// 它手上的活他叫停过，之后没人再对它说话。
  public func stoppedByYou(_ session: SessionState) -> Bool { stops[session.sessionID]?.contains(session.turnOpener?.delivery) == true }

  /// 停在他手里：Cue 记下留给他的，或本来就归他、Cue 没说过不用他回的。
  public func leftToYou(_ session: SessionState) -> Bool { leftByCue(session) || (stopsWithYou(session) && !tookBack(session)) }

  /// 它问的那一句由 Cue 答：归 Cue、没留给他，Cue 也来得及答。Cue 的 Mac 睡着时，同一台上的会话跟它一起睡、一起醒，照样等它；
  /// 别的 Mac 上的还在跑着等，归他。
  func answers(_ session: SessionState) -> Bool {
    let inTime = switch shift {
    case .on: true
    case .asleep: session.hostID == host
    case .down: false
    }
    return inTime && covers(session) && !leftToYou(session)
  }

  /// 不是他开的那一轮，怎么停都不会在他手里的：交给了 Cue，没留给他，他也没叫停过。列「等你」时按它先排掉，其余照 `leftToYou` 认。
  var neverYours: [String] {
    let held = Set(left.map(\.sessionID)).union(stops.keys)
    return tiers.filter { $0.value.tier != .yours && !held.contains($0.key) }.map(\.key)
  }

  /// 归他的停下了；歇下的要等回答读到，替叫它来的那条做完的不算。
  func stopsWithYou(_ session: SessionState) -> Bool {
    guard let stop = session.state.known, SessionState.leftStops.contains(stop), !covers(session) else { return false }
    return stop != .settled || (session.answered && !session.servesCaller)
  }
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
