import Foundation

public struct SessionState: Identifiable, Equatable, Sendable {
  public let id: UUID
  public var sessionID: String
  public var hostID: String
  public var bootID: String?
  public internal(set) var runtimeUntil: Date?
  public internal(set) var offlineMac: String?
  /// 停着，可他不用再管它：正在结束，手上的事都收尾了、要随任务休眠，或被他收回了待办。读会话那一行时盖上（`CueStore.markLeaving`）。
  public internal(set) var leaving = false
  /// 它停着，他说的一句什么时候没送到：最后一句（或说不准送到没有）、它从此停在原处的，不会替他重发，他不管它就不动；早先一句的，他还没看过。同 `leaving`，读会话那一行时盖上（`CueStore.markStops`）。
  public internal(set) var stranded: Date?
  /// 从什么时候起停在他这里。
  public var waitsSince: Date { stranded ?? stateSince }
  /// 这个会话所在的 Mac 关了手机遥控（`RemoteControl`）时它的名字：别的设备上不能对它发话、批准（`remoteOff(at:)`）。
  public internal(set) var remoteOffMac: String?
  /// 这一轮是叫它来的那条会话开的（`calledBy`），不是他直接对它说的：由开这一轮的那句话的来源认（`CueStore.runtimeProjection` 盖上）。
  var servesCaller = false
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
  /// 这一轮做到哪了，一句（`CueStore.writeProgress`）
  public var progress: String?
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
    runtimeUntil: Date? = nil, createdForTaskID: UUID? = nil, calledBy: String? = nil, restoredAt: Date? = nil, progress: String? = nil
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
    self.progress = progress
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

  /// 停稳了的那一刻：手上没活，歇下的回答也读到了。
  var rested: Date? { state.known?.hasPendingWork == true || (state == .known(.settled) && !answered) ? nil : stateSince }

  /// 替叫它来的那条做完的一轮：回答归那一条，不推、不提醒，也不算他的新回复。停下来问他、出错、被打断照常报给他。
  var settledForCaller: Bool { servesCaller && state == .known(.settled) }

  /// 停着，最近一轮一句话也没说（刚开工就被叫停）。
  public var saidNothing: Bool { state == .known(.settled) && answered && lastReply?.isEmpty == true }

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
    .encrypted("subagents", \.subagents), .encrypted("pendingPrompt", \.pendingPrompt), .encrypted("pendingTools", \.pendingTools), .encrypted("progress", \.progress),
    .encrypted("model", \.model), .encrypted("thinking", \.thinking), .encrypted("context", \.context),
    .plain("agent", \.agent, nullable: true), .plain("catalogID", \.catalogID), .plain("turnStartedAt", \.turnStartedAt),
    .plain("answeredAt", \.answeredAt), .plain("failure", \.failure), .plain("bootID", \.bootID), .encrypted("fast", \.fast),
    .plain("createdForTaskID", \.createdForTaskID), .plain("calledBy", \.calledBy), .plain("turnDelivery", \.turnOpener?.delivery), .plain("turnByCue", \.turnOpener?.cue),
    .plain("restoredAt", \.restoredAt), .plain("stateSince", \.stateSince), .plain("createdAt", \.createdAt),
    .plain("modifiedAt", \.modifiedAt), .maintained("writeSeq", "INTEGER NOT NULL DEFAULT 0"), .maintained("openedSteps", "TEXT"), .maintained("wakeConfig", "TEXT"),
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
      calledBy: row[\.calledBy], restoredAt: row[\.restoredAt], progress: ended ? nil : row[\.progress])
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
