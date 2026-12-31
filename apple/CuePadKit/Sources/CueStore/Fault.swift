import CueText
import Foundation

/// 会话出错停下时断在哪。它的 Mac 归好类（`ErrorSummary`）随会话那一行写下，怎么说、归谁、几时接着做都只从这一份推；原话在 `SessionState.detail`。
///
/// 断在源头上的（`Kind.isShared`）不算哪条会话的事：同一处断的几条是一件（`Outage`），由它们的 Mac 试着接回来（App 的 `Recovery`），
/// 不各自等他；要他动手时（`Outage.needsYou`）只有一张卡。只有额度叫醒 Cue，它能换个模型（`CueDuty.reroutes`）。其余的只断了这一条，照旧停在他或 Cue 手里。
public struct Fault: StoredJSON, Hashable, Sendable {
  public enum Kind: String, Codable, Sendable, CaseIterable {
    case login, quota, busy, offline
    /// 这个模型用不了；提供方不肯答；上下文装不下；答到一半到了长度上限
    case model, refused, full, truncated
    case other

    public var isShared: Bool { [.login, .quota, .busy, .offline].contains(self) }

    public init(from decoder: any Decoder) throws {
      self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
    }

    /// 是怎么回事，全 App 只有这几个词
    public var words: ShownText {
      switch self {
      case .login: ShownText("登录过期")
      case .quota: ShownText("额度用完")
      case .busy: ShownText("服务繁忙")
      case .offline: ShownText("连不上")
      case .model: ShownText("模型不可用")
      case .refused: ShownText("模型拒答")
      case .full: ShownText("上下文已满")
      case .truncated: ShownText("回答未完成")
      case .other: ShownText("出错")
      }
    }
  }

  /// 断的是哪一处：哪家 Agent 上的哪个提供方。经中转（magpie）的，登录与额度在中转里，提供方写它背后的那家
  public struct Source: Codable, Hashable, Sendable {
    public var agent: String
    public var provider: String
    public var gateway: String?

    public init(agent: AgentKind, provider: String, gateway: String? = nil) {
      self.agent = agent.rawValue
      self.provider = provider
      self.gateway = gateway
    }

    /// 他认得的名字
    public var name: String { ModelProvider.account(provider) ?? provider.prefix(1).uppercased() + provider.dropFirst() }
  }

  public var kind: Kind
  public var source: Source
  /// 额度几点恢复；提供方没说的没有
  public var until: Date?
  /// 自己接了很久没接上，或接上几回又断（`CueStore.strand`），要他看一眼
  public var stuck: Bool

  public init(_ kind: Kind, at source: Source, until: Date? = nil, stuck: Bool = false) {
    self.kind = kind
    self.source = source
    self.until = until
    self.stuck = stuck
  }

  public init?(stored: String) {
    guard let value = JSONColumn.decode(Self.self, from: stored) else { return nil }
    self = value
  }

  /// 要他动手。等得起的不算：没网、繁忙接着试，额度在一天内恢复的到点接着做
  func needsYou(since: Date) -> Bool {
    if stuck { return true }
    return switch kind {
    case .offline, .busy: false
    case .quota: until.map { $0.timeIntervalSince(since) > Self.patience } ?? true
    default: true
    }
  }

  private static let patience: TimeInterval = 86_400

  /// 要他做的那件事，卡的标题与通知都是这一句
  public var request: String {
    switch kind {
    case .login: String(localized: "重新登录 \(source.name)")
    default: title
    }
  }

  /// 哪一处怎么了
  public var title: String {
    switch kind {
    case .login: String(localized: "\(source.name) 登录过期")
    case .quota: String(localized: "\(source.name) 额度用完")
    case .busy: String(localized: "\(source.name) 服务繁忙")
    case .offline: String(localized: "\(source.name) 连不上")
    default: kind.words.text
    }
  }
}

public enum ModelProvider {
  /// 登着的号叫什么：提供方的名字常是公司（Anthropic），他认得的是产品
  public static func account(_ provider: String) -> String? {
    switch provider.lowercased() {
    case "claude", "anthropic": "Claude"
    case "codex", "openai-codex": "Codex"
    case "openai": "OpenAI"
    case "grok": "Grok"
    case "xai": "xAI"
    case "agy": "Antigravity"
    case let id where id.hasPrefix("deepseek"): "DeepSeek"
    case let id where id.hasPrefix("opencode"): "OpenCode"
    default: nil
    }
  }
}

extension SessionState {
  /// 停在源头断了的地方，等它接回来
  public var halt: Fault? { state == .known(.error) ? fault.flatMap { $0.kind.isShared ? $0 : nil } : nil }

  /// 不论 Cue 接不接：接得了的不找他（`CueDuty.leavesHalt`）
  var haltNeedsYou: Bool { halt?.needsYou(since: stateSince) == true }
}

/// 一处源头断了：停在这里的几条会话，与 Cue 自己。
public struct Outage: Identifiable, Equatable, Sendable {
  public struct ID: Hashable, Sendable {
    public let host: String
    public let kind: Fault.Kind
    public let source: Fault.Source

    init(_ fault: Fault, on host: String) {
      self.host = host
      kind = fault.kind
      source = fault.source
    }
  }

  public let id: ID
  public let fault: Fault
  public let since: Date
  /// 先停的在前；只断了 Cue 时是空的
  public internal(set) var sessions: [SessionState]
  /// 头一条要他动手的：提示由它说。都等得起、都归 Cue 的没有
  public internal(set) var asker: SessionState?
  public var needsYou: Bool { asker != nil || sessions.isEmpty && fault.needsYou(since: since) }

  init(_ fault: Fault, on host: String, since: Date) {
    id = ID(fault, on: host)
    self.fault = fault
    self.since = since
    sessions = []
  }
}

extension CueStore {
  /// 此刻断着的几处，先断的在前；正在结束的、事都收尾了的会话不算。
  public func outages() throws -> [Outage] {
    let erred = WorkState.error.rawValue
    let halted = try narrow(.piSessionStates, column: "state", candidates: "state = '\(erred)'", to: { $0 == erred }) { rows in
      try sessions(rows).filter { $0.halt != nil }
    }
    var outages: [Outage] = []
    let duty = try cueDuty()
    for session in try markStops(halted).filter({ !$0.leaving }).sorted(by: { ($0.stateSince, $0.sessionID) < ($1.stateSince, $1.sessionID) }) {
      let id = Outage.ID(session.fault!, on: session.hostID), index = outages.firstIndex { $0.id == id } ?? outages.endIndex
      if index == outages.endIndex { outages.append(Outage(session.fault!, on: session.hostID, since: session.stateSince)) }
      outages[index].sessions.append(session)
      if outages[index].asker == nil, duty.leavesHalt(session) { outages[index].asker = session }
    }
    if let cue = try cueState(), let fault = cue.fault, fault.kind.isShared, let host = cue.hostID, !outages.contains(where: { $0.id == Outage.ID(fault, on: host) }) {
      outages.append(Outage(fault, on: host, since: cue.modifiedAt))
    }
    return outages
  }

  /// 额度几点恢复：账号的用量报着用满了的，以它为准；没有就照报错里说的
  func resetsAt(_ fault: Fault, model: ModelOption?, on host: String, at now: Date) throws -> Date? {
    guard fault.kind == .quota, let model, let window = try model.quota(in: accountQuotas(on: host))?.binding(at: now, model: model.key.id),
      window.used(at: now) >= 1 else { return fault.until }
    return window.resetsAt
  }

  /// 接不上，或接上又断：这几条要他看一眼。
  public func strand(_ outage: Outage) throws {
    try rewrite(outage) { fault, _ in fault.stuck = true }
  }

  /// 源头换了断法（登录好了，额度又用完了；说好的时刻到了额度还没恢复）：停在这里的跟着换，原话也是新的。
  public func refault(_ outage: Outage, to fault: Fault, saying detail: String) throws {
    try rewrite(outage, detail: detail) { [now = stamp] old, session in
      old = Fault(fault.kind, at: old.source, until: try self.resetsAt(fault, model: session.model, on: session.hostID, at: now))
    }
  }

  private func rewrite(_ outage: Outage, detail: String? = nil, _ edit: (inout Fault, SessionState) throws -> Void) throws {
    try write {
      for session in outage.sessions {
        guard let now = try sessionState(session.sessionID), now.stateSince == session.stateSince, var fault = now.halt else { continue }
        try edit(&fault, now)
        guard fault != now.fault else { continue }
        try db.run(
          "UPDATE piSessionStates SET fault = ?1, detail = COALESCE(?2, detail), modifiedAt = ?3 WHERE id = ?4", [fault, detail, stamp, now.id])
      }
    }
  }

  /// 源头通了，这一条接着做，算原来开这一轮的人的。
  public func resume(_ session: SessionState) throws {
    try write {
      guard let now = try sessionState(session.sessionID), now.halt != nil, now.stateSince == session.stateSince, try pending(for: now).isEmpty else { return }
      _ = try insertRetry(of: now, cue: now.turnOpener?.cue == true)
    }
  }

  /// 出错停下的再来一次：Pi 把断掉的那次请求原样重跑，别家没有这样的接口，对它说一句「继续」。
  public func requestRetry(of session: SessionState) throws -> DeliveryRequest { try write { try insertRetry(of: session, cue: false) } }

  private func insertRetry(of session: SessionState, cue: Bool) throws -> DeliveryRequest {
    let target = SendTarget(kind: .piSession, name: session.title, ref: session.sessionID)
    if session.capabilities.contains(.retry) { return try requestControl(.retry, of: target, on: session.hostID, cue: cue) }
    return try insertDelivery(String(localized: "继续"), to: target, on: session.hostID, mode: .send, origin: cue ? .cue : nil)
  }
}
