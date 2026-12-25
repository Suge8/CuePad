import Foundation

public struct MacAgents: Equatable, Sendable {
  public var hostID: String
  public var name: String?
  public var agents: [MacAgent]
  public var problems: [MacAgentProblem]
  public var modifiedAt: Date

  public init(hostID: String, name: String? = nil, agents: [MacAgent], problems: [MacAgentProblem] = [], modifiedAt: Date) {
    self.hostID = hostID
    self.name = name
    self.agents = agents
    self.problems = problems
    self.modifiedAt = modifiedAt
  }

  public var shownName: String { Self.shownName(name) }
  public static let unnamed = String(localized: "未命名的 Mac")
  static func shownName(_ name: String?) -> String { name ?? unnamed }
  static func nameSQL(host column: String) -> String { "(SELECT name FROM macAgents WHERE macAgents.hostID = \(column))" }

  public func agent(_ kind: AgentKind) -> MacAgent? { agents.first { $0.kind == kind } }

  public func problem(_ kind: AgentKind) -> MacAgentProblem.Reason? { problems.first { $0.kind == kind }?.reason }

  /// 这台 Mac 上能不能用 Codex 实时语音：Codex 查得能用，登的是 ChatGPT 账号（API Key 不行）
  public var callsWithCodex: Bool { agent(.codex)?.models.contains { $0.account?.kind == .apiKey } == false }

  public var kinds: [AgentKind] { agents.map(\.kind) }

  /// 能当 Cue 的（`AgentKind.canBeCue`）
  public var brains: [AgentKind] { kinds.filter(\.canBeCue) }

  /// 在这台 Mac 上开会话用哪家：上次用的那家还能用就是它，否则第一家能用的。一家都没有时抛 `CueStoreError.noAgent`，带着这台 Mac 与各家为什么用不了。
  /// 开会话、Cue 派活、新会话框里的提示都只问这里
  public func launchAgent(_ last: AgentKind?) throws -> MacAgent {
    guard let agent = agents.first(where: { $0.kind == last }) ?? agents.first else { throw CueStoreError.noAgent(self) }
    return agent
  }

  public var whyNone: String { Self.why(problems) }

  /// 能当 Cue 的那几家为什么用不了
  public var whyNoBrain: String { Self.why(problems.filter(\.kind.canBeCue)) }

  private static func why(_ problems: [MacAgentProblem]) -> String {
    problems.isEmpty ? String(localized: "还没查过有哪些 Agent 能用") : problems.map { "\($0.kind.name) \($0.reason)" }.joined(separator: " · ")
  }

  public static func recordID(host: String) -> UUID { DeterministicID.uuid("mac-agents/\(host)") }
}

public struct MacAgent: Codable, Equatable, Sendable, Identifiable {
  public let kind: AgentKind
  public let model: ModelKey?
  public let models: [ModelOption]
  /// 没登录、用的是这家自带的免费模型。旧版本写的记录里没有
  public let runsFree: Bool?

  public var id: AgentKind { kind }

  public init(kind: AgentKind, model: ModelKey?, models: [ModelOption], runsFree: Bool? = nil) {
    self.kind = kind
    self.runsFree = runsFree
    self.model = model
    let missing = model.flatMap { key in models.contains { $0.key == key } ? nil : ModelOption(key: key, name: "", thinkingLevels: []) }
    self.models = (missing.map { [$0] } ?? []) + models
  }

  public var defaultModel: ModelOption? { model.flatMap { key in models.first { $0.key == key } } }
}

public struct MacAgentProblem: Codable, Equatable, Sendable {
  public let kind: AgentKind
  public let reason: Reason

  public init(kind: AgentKind, reason: Reason) {
    self.kind = kind
    self.reason = reason
  }

  public enum Reason: Equatable, Sendable, Codable, CustomStringConvertible {
    case notInstalled
    case notLoggedIn
    case other(ShownText)

    public var description: String {
      switch self {
      case .notInstalled: String(localized: "没装")
      case .notLoggedIn: String(localized: "没登录")
      case .other(let text): text.text
      }
    }
  }
}

/// 每台 Mac 自己写、各端读：能用的 Agent 与各家的模型。
extension MacAgents: Record {
  static let table = Table.macAgents
  static let columns = RecordColumns<MacAgents>(
    .id(\.rowID), .plain("hostID", \.hostID), .encrypted("agents", \.agents), .encrypted("problems", \.problems),
    .plain("modifiedAt", \.modifiedAt), .encrypted("name", \.name),
  )
  private var rowID: UUID { Self.recordID(host: hostID) }
  init(row: RecordRow<MacAgents>) {
    self.init(
      hostID: row[\.hostID], name: row[\.name], agents: row.lenient(\.agents), problems: row.lenient(\.problems), modifiedAt: row[\.modifiedAt])
  }
  init(row: Row) {
    self.init(
      hostID: row.text(1), name: row.textOrNil(5), agents: JSONColumn.decodeList(Lenient<MacAgent>.self, from: row.textOrNil(2)).compactMap(\.value),
      problems: JSONColumn.decodeList(Lenient<MacAgentProblem>.self, from: row.textOrNil(3)).compactMap(\.value),
      modifiedAt: row.date(4))
  }
}

extension CueStore {
  public func recordMacAgents(host: String, name: String?, _ agents: [MacAgent], problems: [MacAgentProblem] = []) throws {
    try write {
      if let stored = try find(MacAgents.self, MacAgents.recordID(host: host)), stored.name == name, stored.agents == agents, stored.problems == problems {
        return
      }
      let record = MacAgents(hostID: host, name: name, agents: agents, problems: problems, modifiedAt: stamp)
      try upsert(record, updating: ["name", "agents", "problems", "modifiedAt"])
    }
  }

  public func allMacAgents() throws -> [MacAgents] {
    try select(MacAgents.self, orderBy: "name, hostID")
  }

  public func macAgents(on host: String) throws -> MacAgents {
    try find(MacAgents.self, MacAgents.recordID(host: host)) ?? MacAgents(hostID: host, agents: [], modifiedAt: .distantPast)
  }
}
