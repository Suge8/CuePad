import Foundation

/// 按内容定 id：报的一样的会话共用一条，不一样的各有一条，谁也不覆盖谁。取值取决于的东西不止 Mac、Agent 与工作目录（Pi 的命令含工作目录 `.pi/` 下的技能、提示词模板与扩展，模型范围也来自项目设置与单个进程的 `--models`）。
/// 一条写下就不再改，不随会话状态的每次变化上传（模型清单可达几十 KB）。会话结束、进程不在了也留着：发话会在后台唤醒它，回复框照这份列命令。
public struct AgentCatalog: Identifiable, Equatable, Sendable {
  public let id: UUID
  public var hostID: String
  public var models: [ModelOption]
  public var commands: [SlashCommand]
  public var modifiedAt: Date

  public init(id: UUID, hostID: String, models: [ModelOption], commands: [SlashCommand], modifiedAt: Date) {
    self.id = id
    self.hostID = hostID
    self.models = models
    self.commands = commands
    self.modifiedAt = modifiedAt
  }

  public static func recordID(host: String, models: [ModelOption], commands: [SlashCommand]) -> UUID {
    DeterministicID.uuid("agent-catalog/\(host)/\(JSONColumn.encode(models))/\(JSONColumn.encode(commands))")
  }

  public init(host: String, models: [ModelOption], commands: [SlashCommand], at now: Date) {
    self.init(id: Self.recordID(host: host, models: models, commands: commands), hostID: host, models: models, commands: commands, modifiedAt: now)
  }
}

/// 会话可换的模型与斜杠命令；id 由主机与内容算出，写下不改。
extension AgentCatalog: Record {
  static let table = Table.agentCatalogs
  static let columns = RecordColumns<AgentCatalog>(
    .id(\.id), .plain("hostID", \.hostID), .encrypted("models", \.models), .encrypted("commands", \.commands),
    .plain("modifiedAt", \.modifiedAt),
  )
  init(row: RecordRow<AgentCatalog>) {
    self.init(id: row[\.id], hostID: row[\.hostID], models: row[\.models], commands: row[\.commands], modifiedAt: row[\.modifiedAt])
  }
}

extension CueStore {
  public func agentCatalog(_ id: UUID) throws -> AgentCatalog? { try find(AgentCatalog.self, id) }

  /// 会话能换成的模型与能用的斜杠命令。模型是它那台 Mac 此刻的，与开新会话同一份（`MacAgents`；它正用着的不在里面时也列着）：会话自己报的停在它起进程那一刻，
  /// 之后新出的没有、下架的还在，只在那台这会儿问不出这家有哪些模型时才用。命令随工作目录不同，一直用它自己报的。
  public func catalog(of session: SessionState) throws -> AgentCatalog? {
    let own = try session.catalogID.flatMap(agentCatalog), host = try macAgents(on: session.hostID)
    var models = session.agent.known.flatMap { host.agent($0) }?.models ?? own?.models ?? []
    if let current = session.model, !models.isEmpty, models.option(current.key) == nil { models.append(current) }
    guard own != nil || !models.isEmpty else { return nil }
    return AgentCatalog(id: session.id, hostID: session.hostID, models: models, commands: own?.commands ?? [], modifiedAt: host.modifiedAt)
  }

  public func defaultModel(of session: SessionState) throws -> ModelOption? {
    try session.agent.known.flatMap { try macAgents(on: session.hostID).agent($0) }?.defaultModel
  }

  func writeCatalog(_ catalog: AgentCatalog) throws {
    _ = try insert(catalog, ignoringExisting: true)
  }

  func dropUnusedCatalogs(host: String) throws {
    try db.run(
      "DELETE FROM agentCatalogs WHERE hostID = ? AND NOT EXISTS (SELECT 1 FROM piSessionStates s WHERE s.catalogID = agentCatalogs.id)",
      [host])
  }
}
