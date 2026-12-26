import CueText
import Foundation

public enum DeliveryStatus: String, Sendable, CaseIterable {
  case pending, executing
  case preparing
  case confirming
  case unconfirmed
  case succeeded
  case failed = "not_delivered"
}

extension DeliveryStatus {
  static let waiting: Set<DeliveryStatus> = [.pending, .preparing]
  static let waitingSQL = sqlList(waiting.sorted { $0.rawValue < $1.rawValue })
  static let open: Set<DeliveryStatus> = waiting.union([.executing, .confirming])
  static let openSQL = sqlList(open.sorted { $0.rawValue < $1.rawValue })
  static let claimed: Set<DeliveryStatus> = [.executing, .confirming, .unconfirmed]
  static let claimedSQL = sqlList(claimed.sorted { $0.rawValue < $1.rawValue })
  static let ending: Set<DeliveryStatus> = open.union([.unconfirmed])
  static let endingSQL = sqlList(ending.sorted { $0.rawValue < $1.rawValue })
}

public enum DeliveryMode: String, Sendable, CaseIterable {
  case send
  case withdraw
  case answer
  case start
  case transcript
  case step
  case liveStep
  case config
  case end
  case stop
  case retry
  case bind
  /// 斜杠命令：正文是以 / 开头的整行，由 Agent 执行；以 Agent 可证实的受理为送达（Pi 执行了扩展命令、压缩做完；OpenCode 的模板经它的命令端点，端点在这一轮开始之后、跑完之前回（2.4.1 实测），`Slash.speaks`）。
  /// 不是“你说的话”：不在对话里挂气泡，带着卡片时只把卡片关联到会话；结果若在会话文件里（压缩）对话里自然有
  case command
  case quota
  case tidy
  case libraryEdit

  public static let requiresReadySession: Set<DeliveryMode> = [.send, .answer, .command, .config, .retry]

  public static let toSession: Set<DeliveryMode> = [.send, .answer, .retry]

  /// 对会话说的话（斜杠命令也算，改设置不算）：在路上时会话算在用，人说的会重开那件事（`reopenTasks(spokenBy:)`）。
  public static let spoken: Set<DeliveryMode> = toSession.union([.command])

  public var landsAsMessage: Bool {
    switch self {
    case .send, .start: true
    case .withdraw, .answer, .transcript, .step, .liveStep, .config, .end, .stop, .retry, .bind, .command, .quota, .tidy, .libraryEdit: false
    }
  }

  static let landsAsMessageSQL = sqlList(allCases.filter(\.landsAsMessage).sorted { $0.rawValue < $1.rawValue })
}

struct StepRequest: StoredJSON {
  var message: UUID
  var item: Int
}

/// `reply`：会话所在的 Mac 取回的详情，办成时写回这条请求（`DeliveryOutcome.fetched`），要它的那台从自己的请求上读；
/// 不放进在跑的那条会话记录：那条这一轮每走一步都改、都整条重传。
struct LiveStepRequest: StoredJSON {
  var session: String
  var calls: [String]
  var reply: ToolCallDetail? = nil
}

public enum StepAddress: Equatable, Sendable {
  case answered(message: UUID, item: Int)
  case running(session: String, calls: [String])
}

public enum StepWrite: Equatable, Sendable {
  case written
  case changed
  case gone
}

/// 一句话是谁说的，不是他（他说的没有来源）。存成一个字符串列：旧版本读到不认识的当他说的。
public enum DeliveryOrigin: RawRepresentable, Hashable, Sendable {
  case cue
  /// 别的会话问的（`cuepad ask`）：`session` 是发问的会话，`turn` 是开了它那一轮的投送（一轮只许问一次按它认），
  /// `over` 是被问那一刻他眼里收件会话的那一停（`SessionState.yourStop`），`loan` 是这句借用收件会话的那一段（`CueStore.turnOwner`）。
  /// 存成 `session:<turn>:<over>:<loan>:<session>`；`loan` 是借之前的那条开轮投送（没有时空着），Cue 的后跟 `c`；还回去了后跟 `r`、同伴那一段停下的毫秒数，出错停的再跟 `e`、被打断的跟 `i`。
  case session(String, turn: UUID, over: YourStop?, loan: Loan = Loan())
  /// 叫它来帮忙的那条会话说的（`CueStore.call`），存成 `call:` 接着 `CallOrigin`。
  case call(CallOrigin)

  private static let sessionPrefix = "session:", callPrefix = "call:"

  public init?(rawValue: String) {
    if rawValue == "cue" {
      self = .cue
      return
    }
    if rawValue.hasPrefix(Self.callPrefix) {
      guard let call = CallOrigin(rawValue.dropFirst(Self.callPrefix.count)) else { return nil }
      self = .call(call)
      return
    }
    guard rawValue.hasPrefix(Self.sessionPrefix) else { return nil }
    let parts = rawValue.dropFirst(Self.sessionPrefix.count).split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
    guard parts.count == 4, let turn = UUID(uuidString: String(parts[0])), !parts[3].isEmpty, let loan = Loan(parts[2]) else { return nil }
    let over = YourStop(parts[1])
    guard over != nil || parts[1].isEmpty else { return nil }
    self = .session(String(parts[3]), turn: turn, over: over, loan: loan)
  }

  public var rawValue: String {
    switch self {
    case .cue: "cue"
    case .session(let session, let turn, let over, let loan):
      "\(Self.turnPrefix(turn))\(over?.stored ?? ""):\(loan.stored):\(session)"
    case .call(let call): Self.callPrefix + call.stored
    }
  }

  /// 同一轮问出的都以它开头（一轮只许问一次按它认）。
  static func turnPrefix(_ turn: UUID) -> String { "\(sessionPrefix)\(turn.uuidString.lowercased()):" }

  /// 说这句的那条会话：问话的，或叫它来帮忙的。
  public var asker: String? {
    switch self {
    case .cue: nil
    case .session(let session, _, _, _): session
    case .call(let call): call.caller
    }
  }

  var over: YourStop? {
    switch self {
    case .cue: nil
    case .session(_, _, let over, _): over
    case .call(let call): call.over
    }
  }

  var loan: Loan? {
    if case .session(_, _, _, let loan) = self { loan } else { nil }
  }

  static let askedSQL = "'\(sessionPrefix)%'", calledSQL = "'\(callPrefix)%'"
}

/// 别的会话问的那句借用收件会话的那一段（`CueStore.turnOwner`）：借之前它是谁的（开轮者；没有就是认不出谁开的），还回去了没有。
public struct Loan: Hashable, Sendable {
  public var from: TurnOpener?
  /// 还回去了：同伴那一段停在哪一停（歇下、出错或被打断）、从何时起，之后的一轮不是它的（发问方读回答截到这里、按这一停报，`askReply`）。
  /// 没还是 nil。
  public var stop: Stop?

  public struct Stop: Hashable, Sendable {
    public var since: Date
    public var state: WorkState
  }

  public init(from: TurnOpener? = nil, stop: Stop? = nil) {
    self.from = from
    self.stop = stop
  }

  var returned: Bool { stop != nil }

  private static let stopMarks: [WorkState: String] = [.settled: "", .error: "e", .interrupted: "i"]

  /// 借之前那条投送的编号（定长，可以没有），Cue 的后跟 `c`；还回去了接着 `r`、毫秒数与那一停的记号（编号里没有 `r`）。
  init?(_ stored: Substring) {
    let mark = stored.firstIndex(of: "r")
    let owner = stored[..<(mark ?? stored.endIndex)]
    if let mark {
      let rest = stored[stored.index(after: mark)...], digits = rest.prefix { $0.isASCII && $0.isNumber }
      guard let ms = Int64(digits), let state = Self.stopMarks.first(where: { $0.value == rest.dropFirst(digits.count) })?.key else { return nil }
      stop = Stop(since: Date(timeIntervalSince1970: Double(ms) / 1000), state: state)
    } else {
      stop = nil
    }
    if owner.isEmpty {
      from = nil
    } else {
      let cue = owner.count == 37 && owner.hasSuffix("c")
      guard let delivery = UUID(uuidString: String(cue ? owner.dropLast() : owner)) else { return nil }
      from = TurnOpener(delivery: delivery, cue: cue)
    }
  }

  var stored: String {
    (from.map { "\($0.delivery.uuidString.lowercased())\($0.cue ? "c" : "")" } ?? "")
      + (stop.map { "r\($0.since.stored)\(Self.stopMarks[$0.state] ?? "")" } ?? "")
  }
}

public struct DeliveryRequest: Identifiable, Equatable, Sendable {
  public let id: UUID
  public var content: String
  public var target: SendTarget
  public var hostID: String
  public var mode: Open<DeliveryMode>
  public var cardID: UUID?
  public var status: Open<DeliveryStatus>
  public var reason: ShownText?
  public var handledBy: String?
  public var createdAt: Date
  public var completedAt: Date?
  public var deadlineAt: Date? = nil
  public var modifiedAt: Date
  public internal(set) var resultReceivedAt: Date?
  public internal(set) var serverAt: Date? = nil
  public var origin: Open<DeliveryOrigin>?
  public internal(set) var reachedServer = false
  public internal(set) var sessionBindingRevision: SessionBindingRevision?

  public internal(set) var coveredEndRequests: Set<UUID> = []

  public var isFromCue: Bool { origin == .known(.cue) }

  /// 别的会话说的（`cuepad ask`、`cuepad call`）：说这句的那条会话。
  public var asker: String? { origin?.known?.asker }

  /// 斜杠命令送到之后等会话开工的最长时间（`SessionState.caughtUp`）：不开新一轮的命令（/name）永远等不到开工；说的话不用它。
  public static let startGrace: TimeInterval = 30

  public var isOpen: Bool { status.known.map(DeliveryStatus.open.contains) ?? false }

  public var isWithdrawable: Bool { status.known.map(DeliveryStatus.waiting.contains) == true }

  public var failure: String? {
    guard status == .known(.failed) else { return nil }
    guard let reason = reason?.text, !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return Self.unexplainedFailure }
    return reason
  }

  public static let phaseLimit: TimeInterval = 600

  public var dispatchDeadline: Date? { serverAt.map { $0.addingTimeInterval(Self.phaseLimit) } }

  static func dispatchDeadlineSQL(_ alias: String) -> String {
    "(\(alias).serverAt + \(Int(phaseLimit * 1000)))"
  }

  public var expiry: ShownText {
    guard status == .known(.preparing), let waiting = reason, waiting != DeliveryPreparation.ready else { return ShownText("到期仍未派发，没有发出，可以重发") }
    return ShownText("到期仍未派发（\(waiting.embedded)），没有发出，可以重发")
  }

  static let withdrawRefused = ShownText("Mac 已经领取，撤不回")

  public static var interruptedReason: ShownText { ShownText("Mac 上的 CuePad 在执行过程中退出，送达尚未确认，不会自动重发") }

  public static var unexplainedFailure: String { String(localized: "Mac 没有说明原因") }

  public var launch: LaunchRequest? { mode == .known(.start) ? LaunchRequest(stored: content) : nil }

  public var attachmentKeys: [String] { CueFormat.attachmentKeys(in: launch?.prompt ?? content) }

  public var bind: BindRequest? { mode == .known(.bind) ? BindRequest(stored: content) : nil }

  public var tidyOrders: [TidyOrder]? { mode == .known(.tidy) ? JSONColumn.decode([TidyOrder].self, from: content) : nil }

  public var libraryEdit: LibraryEdit? { mode == .known(.libraryEdit) ? LibraryEdit(stored: content) : nil }

  public var answer: Answer? { mode == .known(.answer) ? Answer(stored: content) : nil }

  public var step: StepAddress? {
    switch mode {
    case .known(.step): StepRequest(stored: content).map { .answered(message: $0.message, item: $0.item) }
    case .known(.liveStep): LiveStepRequest(stored: content).map { .running(session: $0.session, calls: $0.calls) }
    default: nil
    }
  }

  /// 在跑的那一步取回的详情；会话所在的 Mac 还是旧版时没有，它照旧写进在跑的那条会话记录
  public var stepReply: ToolCallDetail? { mode == .known(.liveStep) ? LiveStepRequest(stored: content)?.reply : nil }

  public var config: SessionConfig? { mode == .known(.config) ? SessionConfig(stored: content) : nil }

  public var isRename: Bool { config?.name != nil }

  public enum EndKind: Equatable, Sendable {
    case explicit
    /// 随任务休眠（宿主按规则 A 发）：`createdFor` 是它最近那件事，没有任务的会话为 nil。
    case task(createdFor: UUID?)

    static let explicitContent = "end"

    private struct TaskContent: StoredJSON {
      let createdForTaskID: UUID?
    }

    var stored: String {
      switch self {
      case .explicit: Self.explicitContent
      case .task(let owner): TaskContent(createdForTaskID: owner).stored
      }
    }

    init?(stored: String) {
      if stored == Self.explicitContent { self = .explicit; return }
      guard let reason = TaskContent(stored: stored) else { return nil }
      self = .task(createdFor: reason.createdForTaskID)
    }
  }

  public var end: EndKind? { mode == .known(.end) ? EndKind(stored: content) : nil }

  public var isEnding: Bool { mode == .known(.end) && status.known.map(DeliveryStatus.ending.contains) == true }

  static func endingSQL(_ alias: String) -> String {
    "(\(alias).mode = '\(DeliveryMode.end.rawValue)' AND \(alias).status IN (\(DeliveryStatus.endingSQL)))"
  }

  static func explicitEndSQL(_ alias: String) -> String {
    "(\(alias).mode = '\(DeliveryMode.end.rawValue)' AND \(alias).content = '\(EndKind.explicitContent)')"
  }

  public static func latestRename(in requests: [DeliveryRequest]) -> DeliveryRequest? { requests.last(where: \.isRename) }

  public var roundTrip: Duration? {
    resultReceivedAt.map { .milliseconds(Int64(($0.timeIntervalSince(createdAt) * 1000).rounded())) }
  }
}

public enum DeliveryOutcome: Sendable {
  case succeeded
  /// 办成了，取回的在跑那一步的详情随这次办成写回请求（`DeliveryRequest.stepReply`）
  case fetched(ToolCallDetail)
  case confirming(@Sendable (DeliveryRequest) async -> DeliveryOutcome)
  case failed(ShownText)
  case unconfirmed(ShownText)
}

extension DeliveryRequest: Record {
  static let table = Table.deliveryRequests
  static let columns = RecordColumns<DeliveryRequest>(
    .id(\.id), .encrypted("content", \.content), .plain("targetKind", \.target.kind), .encrypted("targetName", \.target.name),
    .encrypted("targetRef", \.target.ref), .plain("hostID", \.hostID), .plain("mode", \.mode), .plain("cardID", \.cardID),
    .plain("status", \.status), .encrypted("failure", \.reason), .plain("handledBy", \.handledBy), .plain("createdAt", \.createdAt),
    .plain("completedAt", \.completedAt), .plain("modifiedAt", \.modifiedAt), .local("resultReceivedAt", \.resultReceivedAt),
    .plain("origin", \.origin), .maintained("cueToldAt", "INTEGER"), .maintained("writeSeq", "INTEGER NOT NULL DEFAULT 0"),
    .local("serverAt", \.serverAt), .plain("deadlineAt", \.deadlineAt), .plain("sessionBindingRevision", \.sessionBindingRevision),
    .maintained("arrived", "INTEGER"),
  )
  init(row: RecordRow<DeliveryRequest>) {
    self.init(
      id: row[\.id], content: row[\.content], target: SendTarget(kind: row[\.target.kind], name: row[\.target.name], ref: row[\.target.ref]),
      hostID: row[\.hostID], mode: row[\.mode], cardID: row[\.cardID], status: row[\.status], reason: row[\.reason],
      handledBy: row[\.handledBy], createdAt: row[\.createdAt], completedAt: row[\.completedAt], deadlineAt: row[\.deadlineAt],
      modifiedAt: row[\.modifiedAt], resultReceivedAt: row[\.resultReceivedAt], serverAt: row[\.serverAt], origin: row[\.origin],
      reachedServer: row.extra("reachedServer"), sessionBindingRevision: row[\.sessionBindingRevision])
  }
}

public struct CueOpenedSession: Equatable, Sendable {
  public let session: String
  public let card: UUID?
  public let at: Date
}
