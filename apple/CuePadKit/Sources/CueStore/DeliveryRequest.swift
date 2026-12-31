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
  case login

  public static let requiresReadySession: Set<DeliveryMode> = [.send, .answer, .command, .config, .retry]

  /// 对会话说的话：一定开一轮，人说的让那件事回到进行中（`reopenTasks(spokenBy:)`）。
  public static let toSession: Set<DeliveryMode> = [.send, .answer, .retry]

  /// 他说的话：晚到也照送，不按钟点作废；晚到时后面已有新的话才不送（`CueStore.overdueDelivery`）。别的是指令，过了时候再执行会办错事（停错一轮）。
  static let spoken: Set<DeliveryMode> = [.send, .answer, .start]

  /// 在路上时会话算在用的：说的话与斜杠命令。命令不一定开一轮，开了才算说话（`CueStore.commandOpened`）；改设置都不算。
  public static let occupying: Set<DeliveryMode> = toSession.union([.command])

  /// 那台 Mac 自己办、不经 Agent 的：出错就是没办成，没有说不准的。
  public static let byMac: Set<DeliveryMode> = [.bind, .tidy, .libraryEdit, .login]

  /// 不按时间作废的：改文件认的是底稿，撤回认的是那一条还在不在，那台 Mac 睡多久、回来再办都对。
  static let timeless: Set<DeliveryMode> = [.libraryEdit, .withdraw]

  public var landsAsMessage: Bool {
    switch self {
    case .send, .start: true
    case .withdraw, .answer, .transcript, .step, .liveStep, .config, .end, .stop, .retry, .bind, .command, .quota, .tidy, .libraryEdit, .login: false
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
  /// 叫它来帮忙的那条会话说的（`CueStore.call`），存成 `call:` 接着 `CallOrigin`。
  case call(CallOrigin)

  private static let callPrefix = "call:"

  public init?(rawValue: String) {
    if rawValue == "cue" {
      self = .cue
      return
    }
    guard rawValue.hasPrefix(Self.callPrefix), let call = CallOrigin(rawValue.dropFirst(Self.callPrefix.count)) else { return nil }
    self = .call(call)
  }

  public var rawValue: String {
    switch self {
    case .cue: "cue"
    case .call(let call): Self.callPrefix + call.stored
    }
  }

  /// 说这句的那条会话：叫它来帮忙的。
  public var caller: String? { if case .call(let call) = self { call.caller } else { nil } }

  static let calledSQL = "'\(callPrefix)%'"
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

  /// 叫它来帮忙的那条会话说的（`cuepad call`）：是哪一条。
  public var caller: String? { origin?.known?.caller }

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

  /// 还没派发的这一阶段到什么时候算晚：没人接手的从服务器收下起算，Mac 接手准备的从接手起算；不限时的（`DeliveryMode.timeless`）没有。
  var lateAt: Date? {
    if mode.known.map(DeliveryMode.timeless.contains) == true { return nil }
    let sinceServer = serverAt?.addingTimeInterval(Self.phaseLimit)
    return status == .known(.preparing) ? deadlineAt ?? sinceServer : sinceServer
  }

  static func lateAtSQL(_ alias: String) -> String {
    let sinceServer = "\(alias).serverAt + \(Int(phaseLimit * 1000))"
    return "(CASE \(alias).status WHEN '\(DeliveryStatus.preparing.rawValue)' THEN COALESCE(\(alias).deadlineAt, \(sinceServer)) ELSE \(sinceServer) END)"
  }

  var awaitsMac: Bool { status == .known(.pending) && mode.known.map(DeliveryMode.spoken.contains) == true }

  /// 到点就不派发的时刻；还在等 Mac 来取的话没有。
  public var dispatchDeadline: Date? { awaitsMac ? nil : lateAt }

  public var expiry: ShownText {
    if awaitsMac { return ShownText("到得太晚，后面已有新的话，没有发送，可以重发") }
    guard status == .known(.preparing), let waiting = reason, waiting != DeliveryPreparation.ready else { return ShownText("超时没有发送，可以重发") }
    return ShownText("超时没有发送（\(waiting.embedded)），可以重发")
  }

  static let withdrawRefused = ShownText("Mac 已开始处理，无法撤回")

  public static var interruptedReason: ShownText { ShownText("Mac 上的 CuePad 在处理时退出，未确认是否送达，不会自动重发") }

  public static let lostReason = ShownText("会话里没有这句，没有送到，可以重发")

  public static let startedReason = ShownText("Agent 开始处理这句后就断开了，会话里没有记下，可能已经执行，不会自动重发")

  public static let passedReason = ShownText("这句没有送到，后面说的已经送到了，可以重发")

  public static var unexplainedFailure: String { String(localized: "Mac 没有说明原因") }

  public var launch: LaunchRequest? { mode == .known(.start) ? LaunchRequest(stored: content) : nil }

  public var attachmentKeys: [String] { CueFormat.attachmentKeys(in: launch?.prompt ?? content) }

  /// 他说的话，不带后面只给 Agent 看的那几行（`AgentNote`）。
  public var said: String { AgentNote.removed(from: content) }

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
  /// 登录页取来了，随这次办成写回请求（`LoginRequest.page`）
  case loginPage(LoginPage)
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
