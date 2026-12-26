import Foundation

public struct SessionState: Identifiable, Equatable, Sendable {
  public let id: UUID
  public var sessionID: String
  public var hostID: String
  public var bootID: String?
  public internal(set) var runtimeUntil: Date?
  public internal(set) var offlineMac: String?
  /// 停着，可他不用再管它：正在结束，或手上的事都收尾了、要随任务休眠。读会话那一行时盖上（`CueStore.markLeaving`）。
  public internal(set) var leaving = false
  /// 这个会话所在的 Mac 关了手机遥控（`RemoteControl`）时它的名字：别的设备上不能对它发话、批准（`remoteOff(at:)`）。
  public internal(set) var remoteOffMac: String?
  /// 这一轮是别的会话问出来的（`cuepad ask`）：发问的会话。由开这一轮的那条投送的来源认（`CueStore.runtimeProjection` 盖上），收起了的会话不认。
  public internal(set) var askedBy: String?
  /// 被问、被叫那一刻他眼里的那一停，与 `askedBy` 出自同一条来源（`DeliveryOrigin.over`）。
  var askedOver: YourStop?
  /// 借它答话的那一段（`cuepad ask`），出自同一条来源；叫它来帮忙的不是借。
  var askedLoan: Loan?
  /// 到 `askedOver` 那一停为止它最后说的一段：正常歇下时才读（`yourReply`）。
  var askedReply: String?
  public var title: String
  public var projectID: UUID?
  public var state: Open<WorkState>
  private var storedDetail: String?
  public var detail: String? {
    get { failure?.known == .truncated ? ChatNotice.truncated.label : storedDetail }
    set { storedDetail = newValue }
  }
  public var failure: Open<FailureKind>?

  public var usageURL: URL? { failure?.known == .quota ? model?.account?.usageURL(provider: model?.key.provider ?? "") : nil }
  public var folder: String?
  public var lastPrompt: String?
  public var lastReply: String?
  public var pendingPrompt: String?
  public var pendingTools: ChatMessage.Tools?
  public var answeredAt: Date?
  public var question: Question?
  public var notify: AlertPush?
  public var stateSince: Date
  public var busySince: Date?
  public var turnStartedAt: Date?
  public var turnOpener: TurnOpener?
  public var createdAt: Date
  public var modifiedAt: Date
  public var launchToken: String?
  public var hosted: Bool
  public internal(set) var createdForTaskID: UUID?
  /// 叫它来帮忙的那条会话（`CueStore.call`）：它不挂任务，归属、休眠都跟着那一条。
  public internal(set) var calledBy: String?
  public internal(set) var restoredAt: Date?
  public var subagents: [SubagentState]
  public var model: ModelOption?
  public var thinking: Open<ThinkingLevel>?
  public var fast: Bool?
  public var context: ContextUsage?
  public var agent: Open<AgentKind>
  public var catalogID: UUID?

  public init(
    id: UUID, sessionID: String, hostID: String, title: String, projectID: UUID?, state: Open<WorkState>, detail: String?,
    folder: String?, lastPrompt: String?, lastReply: String?, question: Question?, notify: AlertPush?, stateSince: Date,
    busySince: Date?, createdAt: Date, modifiedAt: Date, launchToken: String? = nil, hosted: Bool = false,
    subagents: [SubagentState] = [], pendingPrompt: String? = nil, pendingTools: ChatMessage.Tools? = nil, model: ModelOption? = nil,
    thinking: Open<ThinkingLevel>? = nil, fast: Bool? = nil, context: ContextUsage? = nil, agent: Open<AgentKind> = .known(.pi), catalogID: UUID? = nil,
    turnStartedAt: Date? = nil, turnOpener: TurnOpener? = nil, answeredAt: Date? = nil, failure: Open<FailureKind>? = nil, bootID: String? = nil,
    runtimeUntil: Date? = nil, createdForTaskID: UUID? = nil, calledBy: String? = nil, restoredAt: Date? = nil
  ) {
    self.id = id
    self.sessionID = sessionID
    self.hostID = hostID
    self.bootID = bootID
    self.runtimeUntil = runtimeUntil
    self.title = title
    self.projectID = projectID
    self.state = state
    self.storedDetail = detail
    self.folder = folder
    self.lastPrompt = lastPrompt
    self.lastReply = lastReply
    self.question = question
    self.notify = notify
    self.stateSince = stateSince
    self.busySince = busySince
    self.createdAt = createdAt
    self.modifiedAt = modifiedAt
    self.launchToken = launchToken
    self.hosted = hosted
    self.createdForTaskID = createdForTaskID
    self.calledBy = calledBy
    self.restoredAt = restoredAt
    self.subagents = subagents
    self.pendingPrompt = pendingPrompt
    self.pendingTools = pendingTools
    self.model = model
    self.thinking = thinking
    self.fast = fast
    self.context = context
    self.agent = agent
    self.catalogID = catalogID
    self.turnStartedAt = turnStartedAt
    self.turnOpener = turnOpener
    self.answeredAt = answeredAt
    self.failure = failure
  }

  public var capabilities: AgentCapabilities { agent.known.map { .of($0, model: model) } ?? [] }


  public var canEnd: Bool { state != .known(.ended) }

  public var canStop: Bool {
    runtimeState.known?.isTurnRunning == true && state != .known(.waitingForUser)
  }

  public var canRetry: Bool {
    state == .known(.error) && capabilities.contains(.retry) && failure?.known?.retries != false
  }

  /// 它停在哪一问上，CuePad 答得了的才有。它的 Mac 睡着时仍是这一问：回答先写好，等它醒来再发。
  public var answerableQuestion: Question? {
    guard state == .known(.waitingForUser), let question, question.isAnswerable else { return nil }
    return question
  }

  public var recap: Recap {
    Recap(lastPrompt: lastPrompt, lastReply: lastReply, pendingPrompt: pendingPrompt, pendingTools: pendingTools, answeredAt: answeredAt)
  }

  public var answered: Bool {
    guard let turnStartedAt, let answeredAt else { return false }
    return answeredAt >= turnStartedAt
  }

  /// 别的会话问出来的那一轮正常歇下：这一停归发问方读回（`cuepad ask --reply`），不论 Cue 值不值班，都不推、不提醒、不叫 Cue 接着推，
  /// 他眼里还是问之前那一停（`yourStop`）。这一轮停下来问它的用户、出错、被打断照常报。
  var settledForAsker: Bool { askedBy != nil && state == .known(.settled) }

  /// 他眼里的这一停：没读、"等你"里的先后与等了多久都按它认。别的会话问出的一轮正常歇下时仍是问之前那一停
  /// （问时记在来源里，`DeliveryOrigin.session`；同伴那一轮的回答不算进去），为那一问开的会话（`CueStore.call`）之前没有停过，没有可读的；
  /// 这一轮停下来问它的用户、出错、被打断时是此刻这一停（照常报给他）。
  public var yourStop: YourStop {
    guard settledForAsker else { return YourStop(since: stateSince, started: hasStarted, answered: answered) }
    return askedOver ?? YourStop(since: .distantPast, started: hasStarted, answered: false)
  }

  /// 他眼里它最后说的那一段，同 `yourStop`：别的会话问出的一轮正常歇下时仍是问之前那段，等他定的那一句才不会被答同伴的话盖掉。
  /// 对话没同步到这台设备时读不到，写最近的。
  public var yourReply: String? { settledForAsker ? askedReply ?? lastReply : lastReply }

  /// 停着，最近一轮一句话也没说（刚开工就被叫停）。
  public var saidNothing: Bool { state == .known(.settled) && yourStop.answered && yourReply?.isEmpty == true }

  /// 它手上的活是哪句话开的：别的会话借它答话的那一段不算它的活，Agent 自己接着开的轮不换（`CueStore.turnOwner`）。
  var work: TurnOpener? { if let askedLoan { askedLoan.from } else { turnOpener } }

  /// Cue 留给他的那一条按哪一停记、认（`CueLeft`）：别的会话问出的一轮还占着它时，不论在跑、歇下、停下来问它的用户、出错、被打断，
  /// 都是问之前那一停（同伴那一段歇下或重跑答完都回到它，其间 Cue 记下、改名单不能记成或清成别的）；其余是他眼里那一停。
  var leftSince: Date { askedOver?.since ?? yourStop.since }

  public func answered(since requestedAt: Date) -> Bool {
    guard let turnStartedAt else { return false }
    return turnStartedAt > requestedAt && answered
  }

  public static let detailSeparator = " · "

  public static func recordID(sessionID: String) -> UUID { DeterministicID.uuid("pi-session/\(sessionID)") }
}

extension SessionState {
  public var shortID: String { String(sessionID.prefix(8)) }
}

/// 会话停下来的一停：从何时起、那时跟他说过话没有、那一轮答没答（`SessionState.yourStop`）。
public struct YourStop: Hashable, Sendable {
  public var since: Date
  public var started: Bool
  public var answered: Bool

  init(since: Date, started: Bool, answered: Bool) {
    (self.since, self.started, self.answered) = (since, started, answered)
  }

  /// 毫秒数，跟他说过话的后跟 `s`、那一轮还答过的后跟 `a`
  init?(_ stored: Substring) {
    let answered = stored.hasSuffix("a"), started = answered || stored.hasSuffix("s")
    guard let ms = Int64(started ? stored.dropLast() : stored) else { return nil }
    self.init(since: Date(timeIntervalSince1970: Double(ms) / 1000), started: started, answered: answered)
  }

  var stored: String { "\(since.stored)\(answered ? "a" : started ? "s" : "")" }
}

/// 按会话一条；notify 是明文通知标志，服务端订阅按它触发手机通知。
extension SessionState: Record {
  static let table = Table.piSessionStates
  static let recapColumns: Set<String> = ["lastPrompt", "lastReply", "pendingPrompt", "pendingTools", "answeredAt"]
  /// 不摆这一轮过程的读取（会话列表、看板）读的列：过程读成空、修改时刻读成 0，不登记这两列，流式每一步只改它们时不醒。
  static let listed = columns.names.map { $0 == "pendingTools" ? "NULL" : $0 == "modifiedAt" ? "0" : $0 }.joined(separator: ", ")
  static let columns = RecordColumns<SessionState>(
    .id(\.id), .plain("sessionID", \.sessionID), .plain("hostID", \.hostID), .encrypted("title", \.title), .plain("projectID", \.projectID),
    .plain("state", \.state), .encrypted("detail", \.detail), .plain("notify", \.notify), .encrypted("folder", \.folder),
    .encrypted("lastPrompt", \.lastPrompt), .encrypted("lastReply", \.lastReply), .encrypted("question", \.question),
    .plain("busySince", \.busySince), .encrypted("launchToken", \.launchToken), .plain("hosted", \.hostedFlag),
    .encrypted("subagents", \.subagents), .encrypted("pendingPrompt", \.pendingPrompt), .encrypted("pendingTools", \.pendingTools),
    .encrypted("model", \.model), .encrypted("thinking", \.thinking), .encrypted("context", \.context),
    .plain("agent", \.agent, nullable: true), .plain("catalogID", \.catalogID), .plain("turnStartedAt", \.turnStartedAt),
    .plain("answeredAt", \.answeredAt), .plain("failure", \.failure), .plain("bootID", \.bootID), .encrypted("fast", \.fast),
    .plain("createdForTaskID", \.createdForTaskID), .plain("calledBy", \.calledBy), .plain("turnDelivery", \.turnOpener?.delivery), .plain("turnByCue", \.turnOpener?.cue),
    .plain("restoredAt", \.restoredAt), .plain("stateSince", \.stateSince), .plain("createdAt", \.createdAt),
    .plain("modifiedAt", \.modifiedAt), .maintained("writeSeq", "INTEGER NOT NULL DEFAULT 0"), .maintained("openedSteps", "TEXT"),
  )

  /// 托管的存 1，不托管的存空。
  private var hostedFlag: Bool? { hosted ? true : nil }

  init(row: RecordRow<SessionState>) {
    let state = row[\.state], ended = state == .known(.ended)
    self.init(
      id: row[\.id], sessionID: row[\.sessionID], hostID: row[\.hostID], title: row[\.title], projectID: row[\.projectID],
      state: state, detail: row[\.detail], folder: row[\.folder], lastPrompt: row[\.lastPrompt], lastReply: row[\.lastReply],
      question: row[\.question], notify: row[\.notify], stateSince: row[\.stateSince], busySince: row[\.busySince],
      createdAt: row[\.createdAt], modifiedAt: row[\.modifiedAt], launchToken: row[\.launchToken], hosted: row[\.hostedFlag] == true,
      subagents: row[\.subagents], pendingPrompt: ended ? nil : row[\.pendingPrompt], pendingTools: ended ? nil : row[\.pendingTools],
      model: row[\.model], thinking: row[\.thinking], fast: row[\.fast], context: row[\.context], agent: row[\.agent],
      catalogID: row[\.catalogID], turnStartedAt: row[\.turnStartedAt],
      turnOpener: row[\.turnOpener?.delivery].map { TurnOpener(delivery: $0, cue: row[\.turnOpener?.cue] == true) },
      answeredAt: row[\.answeredAt], failure: row[\.failure], bootID: row[\.bootID], createdForTaskID: row[\.createdForTaskID],
      calledBy: row[\.calledBy], restoredAt: row[\.restoredAt])
  }
}

public struct TurnOpener: Equatable, Hashable, Sendable {
  public let delivery: UUID
  public let cue: Bool

  public init(delivery: UUID, cue: Bool) {
    self.delivery = delivery
    self.cue = cue
  }
}

extension SubagentState {
  public var isRunning: Bool { phase == .known(.running) }
}
