import Foundation

public enum Mark: Hashable, Sendable {
  case cueRead
  case sessionSeen(String)
  case sessionUnread(String)
  case tier(String, CueTier)
  /// 那台 Mac 开没开手机遥控（`RemoteControl`）：两种各一条记录，后写的算。
  case remote(String, allowed: Bool)
  /// 手机与 iPad 收不收这一类推送（`pushAlertsMuted`）：推送是 iCloud 的订阅，同一个账号的手机与 iPad 共用，所以开关也共用；两种各一条，后写的算。
  case pushAlerts(AlertKind, on: Bool)
  /// 一件事离开了这条会话：被解绑（`own`，会话自成一件事），或交给了别的会话、他撤回划掉时连带删了为那句话建的那件（`discardUnusedEmptyTask`）。
  /// 由动手的那台在同一次写入里记，两种各一条、记最近一次；
  /// 与它挂着的、关掉了的事的时间比，定"最近离开它的那件是怎么离开的"（`departure(of:)`）。
  case sessionLeft(String, own: Bool)
  /// 他最近一次不带卡对这条会话说话（说的话、回答、重试、斜杠命令；Cue 说的不算）：由说话的那台在同一次写入里记，随同步走。
  /// 事交走、删掉、归档离开它之后他又说过话，它就自成一件事，同被解绑（`latestDeparture`）。
  case spokenTo(String)
  /// 他叫停了会话手上的活（Cue 叫停的不算），由它所在的 Mac 办停止请求时记，随同步走。活按开它的那句话认（`SessionState.work`，
  /// 认不出的空着）：之后 Agent 自己接着跑、别的会话来问、进程退了再叫醒都还是这一件，直到有人再对它说话。
  case stopped(String, work: UUID?)
  /// 这张空任务是自动收进回收站的（宿主收被盖住、多出来的，撤回、划掉时删没用上的；`dropEmptyTask`）：收的那一次写入里记下，时刻就是它
  /// 进回收站的时刻，随同步走，之后不再变。被恢复、又被人删掉的，删的时刻晚于它，不算（`collectedEmptyTask`）。
  case collected(UUID)
  /// 交给 Agent 的正文：哪张卡、哪一版、由哪句话带去的（开会话、说给它的话；挂上会话的、它自己改的没有），交的那一刻记，随同步走。
  /// 算数的最近一次与现在的正文对不上，就是改动还没告诉它（`untold`）。
  case handed(UUID, version: String, by: UUID?)
  /// 没送到就清掉的话（撤回、划掉、过期），它带的正文不算交过（`handed`）；送到了的请求也会清掉，光看请求在不在分不出来。
  case unheard(UUID)

  static let tierPrefix = "tier."
  static let remoteOn = "remote.on"
  static let remoteOff = "remote.off"
  static func pushAlerts(_ kind: AlertKind, on: Bool) -> String { "alerts.\(kind.rawValue).\(on ? "on" : "off")" }
  static func sessionLeft(own: Bool) -> String { own ? "sessionLeft.own" : "sessionLeft.handed" }
  static let seenKind = "sessionSeen"
  static let unreadKind = "sessionUnread"
  static let spokenToKind = "sessionSpokenTo"
  static let stoppedKind = "sessionStopped"
  static let collectedKind = "cardCollected"
  static let handedKind = "cardHanded"
  static let unheardKind = "deliveryUnheard"

  var kind: String {
    switch self {
    case .cueRead: "cueRead"
    case .sessionSeen: Self.seenKind
    case .sessionUnread: Self.unreadKind
    case .tier(_, let tier): Self.tierPrefix + tier.rawValue
    case .remote(_, let allowed): allowed ? Self.remoteOn : Self.remoteOff
    case .pushAlerts(let kind, let on): Self.pushAlerts(kind, on: on)
    case .sessionLeft(_, let own): Self.sessionLeft(own: own)
    case .spokenTo: Self.spokenToKind
    case .stopped: Self.stoppedKind
    case .collected: Self.collectedKind
    case .handed: Self.handedKind
    case .unheard: Self.unheardKind
    }
  }

  var subject: String {
    switch self {
    case .cueRead: ""
    case .sessionSeen(let session), .sessionUnread(let session), .tier(let session, _), .sessionLeft(let session, _), .spokenTo(let session): session
    case .stopped(let session, let work): "\(work?.uuidString.lowercased() ?? ""):\(session)"
    case .remote(let host, _): host
    case .pushAlerts: ""
    case .collected(let card): card.uuidString.lowercased()
    case .handed(let card, let version, let delivery): "\(card.uuidString.lowercased()):\(version)" + (delivery.map { ":\($0.uuidString.lowercased())" } ?? "")
    case .unheard(let delivery): delivery.uuidString.lowercased()
    }
  }

  var id: UUID { DeterministicID.uuid("mark/\(kind)/\(subject)") }

  static func stopped(subject: String) -> (session: String, work: UUID?) {
    let parts = subject.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
    return (String(parts[1]), UUID(uuidString: String(parts[0])))
  }

  static func handed(subject: String) -> (version: String, by: UUID?) {
    let parts = subject.split(separator: ":")
    return (String(parts[1]), parts.count > 2 ? UUID(uuidString: String(parts[2])) : nil)
  }
}

/// 读写它的 SQL 在本文件的 `CueStore` 扩展里，不经记录类型。
extension Mark {
  static let columns = RecordColumns<Mark>(
    .id(\.id), .plain("kind", \.kind), .plain("subject", \.subject), .maintained("modifiedAt", "INTEGER NOT NULL", .plain),
    .maintained("writeSeq", "INTEGER NOT NULL DEFAULT 0"),
  )
}

public struct SessionMarks: Equatable, Sendable {
  public var seen: Date?
  public var unread: Date?

  public init(seen: Date? = nil, unread: Date? = nil) {
    self.seen = seen
    self.unread = unread
  }
}

extension SessionState {
  public func isUnread(_ marks: SessionMarks?, at now: Date) -> Bool {
    isSettledReply && unreadSince(marks) > (marks?.seen ?? .distantPast) && now < unreadUntil(marks)
  }

  public func unreadUntil(_ marks: SessionMarks?) -> Date { unreadSince(marks).addingTimeInterval(Self.unreadWindow) }

  private func unreadSince(_ marks: SessionMarks?) -> Date { max(yourStop.since, marks?.unread ?? .distantPast) }

  public func canMarkUnread(_ marks: SessionMarks?, at now: Date) -> Bool { isSettledReply && !isUnread(marks, at: now) }

  public static let unreadWindow: TimeInterval = 7 * 86_400

  public var hasStarted: Bool { lastPrompt != nil || lastReply != nil || pendingPrompt != nil }

  /// 他眼里那一停跟他说过话：只有同伴问出的一轮里说过的会话没有可读的，也标不了没读（`yourStop`）
  private var isSettledReply: Bool { runtimeState == .known(.settled) && yourStop.started }
}

extension CueStore {
  /// 手机与 iPad 关掉了的那几类推送（`Mark.pushAlerts`）；没动过算开着。
  public func pushAlertsMuted() throws -> Set<AlertKind> {
    Set(try AlertKind.allCases.filter { kind in
      try db.first(
        "SELECT kind FROM marks WHERE kind IN (?, ?) AND subject = '' ORDER BY modifiedAt DESC LIMIT 1",
        [Mark.pushAlerts(kind, on: true), Mark.pushAlerts(kind, on: false)]) { $0.text(0) == Mark.pushAlerts(kind, on: false) } ?? false
    })
  }

  public func setPushAlerts(_ kind: AlertKind, on: Bool) throws {
    try write {
      guard try pushAlertsMuted().contains(kind) == on else { return }
      try putMark(.pushAlerts(kind, on: on), at: stamp)
    }
  }

  public func mark(_ mark: Mark, at moment: Date? = nil) throws {
    try write { try putMark(mark, at: moment ?? stamp) }
  }

  func putMark(_ mark: Mark, at moment: Date) throws {
    try db.run(
      """
      INSERT INTO marks (id, kind, subject, modifiedAt) VALUES (?1, ?2, ?3, ?4)
      ON CONFLICT(id) DO UPDATE SET modifiedAt = excluded.modifiedAt WHERE excluded.modifiedAt > marks.modifiedAt
      """, [mark.id, mark.kind, mark.subject, moment])
  }

  public func sessionMarks() throws -> [String: SessionMarks] {
    try sessionMarks(
      where: "(modifiedAt >= ? OR subject IN (SELECT targetRef FROM deliveryRequests WHERE status <> ? AND targetRef IS NOT NULL))",
      [timing.now().addingTimeInterval(-SessionState.unreadWindow), DeliveryStatus.succeeded.rawValue])
  }

  func sessionMarks(_ session: String) throws -> SessionMarks { try sessionMarks(where: "subject = ?", [session])[session] ?? SessionMarks() }

  private func sessionMarks(where condition: String, _ arguments: [any SQLBindable]) throws -> [String: SessionMarks] {
    var marks: [String: SessionMarks] = [:]
    for (kind, session, at) in try db.query(
      "SELECT kind, subject, modifiedAt FROM marks WHERE kind IN ('\(Mark.seenKind)', '\(Mark.unreadKind)') AND \(condition)", arguments,
      { ($0.text(0), $0.text(1), $0.date(2)) })
    {
      if kind == Mark.seenKind { marks[session, default: SessionMarks()].seen = at } else { marks[session, default: SessionMarks()].unread = at }
    }
    return marks
  }
}
