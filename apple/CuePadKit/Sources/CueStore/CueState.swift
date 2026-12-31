import CueText
import Foundation

public struct CueState: Equatable, Sendable {
  public var state: Open<WorkState>
  public var hostID: String?
  public var bootID: String?
  public var runtimeUntil: Date?
  public var runtimeState: Open<WorkState> { runtimeUntil == nil ? .unknown("unconfirmed") : state }
  public var detail: String?
  /// 它自己断在哪，没有别家可换
  public var fault: Fault?
  public var step: CueActivity.Touch?
  public var round: UUID?
  public var context: CueContext?
  public var left: [CueLeft]
  public var modifiedAt: Date

  public init(
    state: Open<WorkState>, detail: String? = nil, fault: Fault? = nil, step: CueActivity.Touch? = nil, round: UUID? = nil, context: CueContext? = nil, left: [CueLeft] = [],
    modifiedAt: Date, hostID: String? = nil, bootID: String? = nil, runtimeUntil: Date? = nil
  ) {
    self.hostID = hostID
    self.bootID = bootID
    self.runtimeUntil = runtimeUntil
    self.left = left
    self.state = state
    self.detail = detail
    self.fault = fault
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

  public var isSessionActivity: Bool { if case .sessionActivity = self { true } else { false } }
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
  /// 会话问 Cue 时手上的那件活（开它的那句，同 `Mark.stopped`）
  var work: UUID?

  public init(kind: CueChange.Kind, session: String? = nil, task: UUID? = nil) {
    self.init(kind: kind, session: session, task: task, work: nil)
  }

  init(kind: CueChange.Kind, session: String?, task: UUID? = nil, work: UUID?) {
    self.kind = kind
    self.session = session
    self.task = task
    self.work = work
  }

  public init(_ change: CueChange) {
    self.init(kind: change.kind, session: change.session?.sessionID, task: (change.leaf ?? change.task)?.id)
  }
}

/// Cue 给一条会话记下的两样：这一停留给他看（`since`），它在等另一条会话（`waits`）。两样互不相干，改一样不动另一样；
/// 只由值班的 Mac 写（`CueStore.putLeft`），Cue 再对它说话就都拿掉。
public struct CueLeft: StoredJSON, Hashable, Sendable {
  /// 等 `on` 那条再停下。`seen` 是让它等时那条停着的那一停，在做着的空着。
  /// `work` 是让它等时它做完停着的那件活（开它的那句）：这一停不算等他。先给他看的（`CueDuty.hisFirst`）空着。
  public struct Wait: Codable, Hashable, Sendable {
    public let on: String
    let seen: Date?
    let work: UUID?
  }

  public var sessionID: String
  /// 留给他的是哪一停。只在等别的会话的记的是从哪一刻起等，对不上任何一停：不认 `waits` 的旧版就当没有这一条
  public var since: Date
  public var waits: Wait?

  init(sessionID: String, since: Date, waits: Wait? = nil) {
    self.sessionID = sessionID
    self.since = since
    self.waits = waits
  }

  /// 这条会话此刻的那一停。
  public init(stopOf session: SessionState) {
    self.init(sessionID: session.sessionID, since: session.stateSince)
  }

  /// 留给他的就是它此刻这一停。
  public func holds(for session: SessionState) -> Bool {
    session.sessionID == sessionID && session.stateSince.stored == since.stored
  }

  /// 它在等的那条：中间他对它说过话也照样等，它结束了才作罢。
  func waiting(_ session: SessionState) -> Wait? { session.sessionID == sessionID && session.state != .known(.ended) ? waits : nil }
}

/// 会话对 Cue 说的一句，Cue 还没接过去（`CueStore.unheard`）。
public struct CueHeard: Equatable, Sendable {
  public let id: UUID
  public let text: String
  /// 问它时手上的那件活
  let work: UUID?
}

/// 停下来的会话归谁，只问这里：归 Cue、留给了他，或本来就是他的。没启用 Cue 时也问这里：班次是 `off`，停下的都归他。
public struct CueDuty: Equatable, Sendable {
  /// Cue 此刻接不接得了活：它的 Mac 睡着、关了是 `asleep`，起不来是 `down`，没启用是 `off`。
  /// 睡着的醒来会接着管，停下的归谁不变（等他的不会因为 Mac 合盖就不等了），只是问它的来不来得及等另算（`inTime`）；起不来、没启用的没人接，停下的都归他。
  public enum Shift: String, Sendable {
    case on, asleep, down, off

    var takesOver: Bool { self == .on || self == .asleep }
  }

  /// 没启用 Cue，也没有它留下的记录。
  public static let off = CueDuty(name: "", shift: .off)

  /// 停下来的会话等的不是他：等 Cue 回话，或等 Cue 让它等的那条。
  public enum Wait: Equatable, Sendable {
    case cue
    case session(CueLeft.Wait)
  }

  public var name: String
  /// Cue 留给他回的，与让它等着别的会话的
  public var left: [CueLeft]
  /// 会话问了、Cue 还没接过去的，按会话列着
  var asks: [String: [CueHeard]]
  public var tiers: [String: TierChoice]
  /// 他叫停过的活，按会话列着开活的那句（`Mark.stopped`）。
  public var stops: [String: Set<UUID?>]
  /// Cue 最近一次收回留给他回的是什么时候（`Mark.takenBack`）
  public var takenBack: [String: Date]
  public var laters: Laters
  /// 值班的那台 Mac
  public var host: String?
  public var shift: Shift

  public init(
    name: String, left: [CueLeft] = [], asks: [String: [CueHeard]] = [:], tiers: [String: TierChoice] = [:],
    stops: [String: Set<UUID?>] = [:], takenBack: [String: Date] = [:], laters: Laters = Laters(), host: String? = nil, shift: Shift = .on
  ) {
    self.name = name
    self.left = left
    self.asks = asks
    self.tiers = tiers
    self.stops = stops
    self.takenBack = takenBack
    self.laters = laters
    self.host = host
    self.shift = shift
  }

  public func tier(of session: SessionState) -> CueTier { tiers[session.sessionID]?.tier ?? .yours }

  /// 一停下就归 Cue：它接得了活，会话交给了它，也不是他自己在聊的那一轮。
  func covers(_ session: SessionState) -> Bool { shift.takesOver && handedOver(session) && !yourRound(session) }

  /// 他交给了 Cue：没叫停，档位也管此刻这一停。
  private func handedOver(_ session: SessionState) -> Bool {
    guard !stoppedByYou(session) else { return false }
    return switch tier(of: session) {
    case .yours: false
    case .push: session.state != .known(.waitingForUser)
    case .full: true
    }
  }

  /// 他亲口开的那一轮先归他：做完了、在问的他等着看。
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

  /// 这一停哪一刻起轮到 Cue：归它的、问了它的当场就是，他自己在聊的那一轮先等他一阵；轮不到的、在等别的会话的（`CueStore.owed` 看等到了没有）是 nil。
  /// 当场的不拿停下那一刻与钟比：会话那台的钟快一点，就成了还没停下，两头都不管它。
  func turn(of session: SessionState) -> Date? {
    guard session.state.known?.isStopped == true, session.halt == nil || session.halt?.kind == .quota else { return nil }
    if let wait = wait(of: session) { return wait == .cue ? .distantPast : nil }
    guard handedOver(session) else { return nil }
    return yourRound(session) ? session.stateSince + Self.patience : .distantPast
  }

  /// 轮到 Cue 了没有：它问的由 Cue 答，得先轮到它。
  func reaches(_ session: SessionState, at now: Date) -> Bool { turn(of: session).map { $0 <= now } == true }

  /// 他开的一轮先给他看：正做着的，停下了还没轮到 Cue 的。
  func hisFirst(_ session: SessionState, at now: Date) -> Bool { yourRound(session) && !reaches(session, at: now) }

  /// 轮到了 Cue，它还没留给他：叫醒它的就是这些。
  public func owes(_ session: SessionState, at now: Date) -> Bool { reaches(session, at: now) && !leftByCue(session) }

  /// 额度用完的由 Cue 换个有余量的模型，它接得了、没留给他就不找他。断在别的源头上（登录、没网）换不了，也不叫醒它。
  func reroutes(_ session: SessionState) -> Bool { session.halt?.kind == .quota && inTime(for: session) && turn(of: session) != nil && !leftByCue(session) }

  /// 断在源头的这一条要他动手，Cue 也接不了。界面、个数与提示都问这一句
  func leavesHalt(_ session: SessionState) -> Bool { session.haltNeedsYou && !reroutes(session) }

  func leftByCue(_ session: SessionState) -> Bool { left.contains { $0.holds(for: session) } }

  /// 它停下来等的是 Cue 或别的会话，不是他。让它等时问的话都有了着落（`CueStore.wait`），还没接过去的是之后问的，先等 Cue。
  /// 在等别的会话时，Cue 开的一轮（「先歇着，合了告诉你」）停下还是等着，他开的一轮停下归他。
  public func wait(of session: SessionState) -> Wait? {
    guard session.state == .known(.settled), !session.leaving, inTime(for: session), !stoppedByYou(session), !leftByCue(session) else { return nil }
    if !asking(session).isEmpty { return .cue }
    return waiting(session).flatMap { session.turnOpener?.cue == true || session.turnOpener?.delivery == $0.work ? .session($0) : nil }
  }

  /// Cue 让它等着的那条，不论它这一停归谁。
  public func waiting(_ session: SessionState) -> CueLeft.Wait? { left.lazy.compactMap { $0.waiting(session) }.first }

  /// 手上这件活里问了 Cue、还在等回话的。之后他又对它说过话的不算：那一轮做完先归他。
  func asking(_ session: SessionState) -> [CueHeard] {
    asks[session.sessionID]?.filter { $0.work == session.turnOpener?.delivery } ?? []
  }

  /// Cue 说过这一停不用他回。
  func tookBack(_ session: SessionState) -> Bool { takenBack[session.sessionID].map { $0 >= session.stateSince } == true }

  /// 它手上的活他叫停过，之后没人再对它说话。
  public func stoppedByYou(_ session: SessionState) -> Bool { stops[session.sessionID]?.contains(session.turnOpener?.delivery) == true }

  /// 停在他手里：Cue 记下留给他的，或本来就归他、Cue 没说过不用他回的。
  /// 断在源头的不在这里，在那一处的卡上（`Outage`）。
  public func leftToYou(_ session: SessionState) -> Bool { session.halt == nil && (leftByCue(session) || (stopsWithYou(session) && !tookBack(session))) }

  /// 它问的那一句由 Cue 答：归 Cue、没留给他，Cue 也来得及答。
  func answers(_ session: SessionState) -> Bool { inTime(for: session) && covers(session) && !leftToYou(session) }

  /// 等得到 Cue。Cue 的 Mac 睡着时，同一台上的会话跟它一起睡、一起醒，照样等它；别的 Mac 上的还在跑着等，归他。
  private func inTime(for session: SessionState) -> Bool {
    switch shift {
    case .on: true
    case .asleep: session.hostID == host
    case .down, .off: false
    }
  }

  /// 不是他开的那一轮，怎么停都不会在他手里的：交给了 Cue，没留给他，他也没叫停过。列「等你」时按它先排掉，其余照 `leftToYou` 认。
  var neverYours: [String] {
    guard shift.takesOver else { return [] }
    let held = Set(left.map(\.sessionID)).union(stops.keys)
    return tiers.filter { $0.value.tier != .yours && !held.contains($0.key) }.map(\.key)
  }

  /// 归他的停下了；歇下的要等回答读到，替叫它来的那条做完的不算。
  func stopsWithYou(_ session: SessionState) -> Bool {
    guard let stop = session.state.known, SessionState.leftStops.contains(stop), session.halt == nil, !covers(session), wait(of: session) == nil else { return false }
    return stop != .settled || (session.answered && !session.servesCaller)
  }
}

/// 此刻在做什么（round 是在跑的那一轮）。
extension CueState: Record {
  static let table = Table.cueState
  static let columns = RecordColumns<CueState>(
    .id(\.rowID), .plain("state", \.state), .encrypted("detail", \.detail), .plain("modifiedAt", \.modifiedAt), .plain("round", \.round),
    .plain("context", \.context), .plain("leftToYou", \.left), .encrypted("step", \.step), .plain("hostID", \.hostID), .plain("bootID", \.bootID),
    .encrypted("fault", \.fault),
  )

  private var rowID: UUID { Self.recordID }

  init(row: RecordRow<CueState>) {
    self.init(
      state: row[\.state], detail: row[\.detail], fault: row[\.fault], step: row[\.step], round: row[\.round], context: row[\.context], left: row[\.left],
      modifiedAt: row[\.modifiedAt], hostID: row[\.hostID], bootID: row[\.bootID])
  }
}
