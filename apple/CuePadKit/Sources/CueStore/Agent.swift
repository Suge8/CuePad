import Foundation

public enum AgentKind: String, CaseIterable, Sendable, Identifiable, Codable {
  case pi
  case claudeCode = "claude"
  case codex
  case opencode
  case grok
  case dsh
  case agy

  public var id: Self { self }

  /// 对它说的一句到了没有，凭什么说（App 的 `DeliveryConfirmation`）。
  public enum DeliveryProof: Sendable {
    /// 会话记录里有这句的编号，读到了才写。没有、当时接它的进程也走了，就是没读到
    case record
    /// 它的回执：回之前已写进它自己的库，崩了重开也会读到；同一个编号再交只算一句
    case receipt
    /// 都没有：会话记录不带编号，回执只说开跑
    case unknowable
  }

  public var deliveryProof: DeliveryProof {
    switch self {
    case .pi, .claudeCode, .codex, .grok: .record
    case .opencode, .dsh: .receipt
    case .agy: .unknowable
    }
  }

  /// 会话的标题它自己请模型起，CuePad 不再起一遍
  public var titlesSessions: Bool { self != .pi && self != .codex }

  /// 一步开跑就写进自己的会话记录：在跑的那一步，过程里列得出来。Codex、OpenCode 跑完一步才写，Antigravity 的一轮做完才进库。
  /// 跟着各家的读法（CueBridge 里各家的 `…History`）变，对不上时在跑的那一步要么说两遍、要么哪里都没有（`RealLiveAgentTests` 拿真 Agent 对）
  public var listsRunningSteps: Bool {
    switch self {
    case .pi, .claudeCode, .grok, .dsh: true
    case .codex, .opencode, .agy: false
    }
  }

  public var name: String {
    switch self {
    case .pi: "Pi"
    case .claudeCode: "Claude Code"
    case .codex: "Codex"
    case .opencode: "OpenCode"
    case .grok: "Grok Build"
    case .dsh: "DeepSeek Harness"
    case .agy: "Antigravity"
    }
  }

  /// CuePad 的 Pi 扩展设在它所在进程环境里的会话 id：用户在 CuePad 里看的那个会话。FireCode 子代理与它同进程，命令里的
  /// `PI_SESSION_ID` 是子代理自己的会话（CuePad 不列），所以 `cuepad` 先认这个，子代理开的预览也落在用户看的对话旁边。
  public static let watchedSessionVariable = "CUEPAD_SESSION_ID"

  public var sessionVariable: String {
    switch self {
    case .pi: "PI_SESSION_ID"
    case .claudeCode: "CLAUDE_CODE_SESSION_ID"
    case .codex: "CODEX_THREAD_ID"
    case .opencode: "OPENCODE_SESSION_ID"
    case .grok: "GROK_SESSION_ID"
    case .dsh: "DSH_SESSION_ID"
    case .agy: "ANTIGRAVITY_CONVERSATION_ID"
    }
  }

  public static let sessionVariables = [watchedSessionVariable] + allCases.map(\.sessionVariable)

  /// Claude Code、Codex、Grok Build、Antigravity 的模型名在它们自己的命名空间里（`opus`、`gpt-5.1`、`grok-4.6`、`gemini-4-hydrogen`），提供方就写成这家；Pi、OpenCode、dsh 的模型本身带提供方，为 nil。
  public var modelProvider: String? {
    switch self {
    case .claudeCode, .codex, .grok, .agy: rawValue
    case .pi, .opencode, .dsh: nil
    }
  }

  /// 能不能当 Cue 的大脑：大脑要整份换掉系统提示、只留读文件的工具。Antigravity 只能追加系统提示，限工具要自定义 Agent
  /// （那样每轮额度用得快几倍，也越过它的条款不改身份提示词的线），它的工具权限大脑又一律放行，所以不当。
  public var canBeCue: Bool { self != .agy }

  /// 这家自己报的额度记在哪个号上：这台 Mac 上它此刻登着的那一个。官方输出没有能跨家对上的账号 id（Codex 有，但别家看不到它），
  /// 所以同一个号经两家看到就是两行（`AccountQuota.reporter` 认出哪家报的）。Pi 看得到的号按授权分区各报各的（扩展给的 `ModelAccount`），为 nil。
  public var quotaAccount: ModelAccount? { modelProvider.map { _ in ModelAccount(kind: .oauth, scope: rawValue) } }

  /// 报这条额度的家：提供方与号都是某家自己的（`quotaAccount`）就是它，其余都是 Pi 的扩展报的（Pi 的分区是哈希，撞不上家名）。
  public static func reporter(provider: String, account: ModelAccount?) -> AgentKind {
    allCases.first { $0.modelProvider == provider && $0.quotaAccount == account } ?? .pi
  }

  public func modelRef(_ key: ModelKey) -> String { modelProvider != nil ? key.id : "\(key.provider)/\(key.id)" }

  public func modelKey(_ ref: String) -> ModelKey? {
    let parts = ref.split(separator: "/", maxSplits: 1).map(String.init)
    if parts.count == 2 { return ModelKey(provider: parts[0], id: parts[1]) }
    guard parts.count == 1, let modelProvider else { return nil }
    return ModelKey(provider: modelProvider, id: parts[0])
  }

  public func requiredModelKey(_ ref: String) throws -> ModelKey {
    guard let key = modelKey(ref) else { throw CueStoreError.invalidModel(name) }
    return key
  }
}

public struct AgentCapabilities: OptionSet, Sendable, Hashable {
  public let rawValue: Int
  public init(rawValue: Int) { self.rawValue = rawValue }

  public static let images = AgentCapabilities(rawValue: 1 << 0)
  public static let retry = AgentCapabilities(rawValue: 1 << 1)
  /// 能给会话改名（`SessionConfig.name`）：Antigravity 的 ACP 没有改名。
  public static let rename = AgentCapabilities(rawValue: 1 << 2)

  public static func of(_ agent: AgentKind, model: ModelOption?) -> AgentCapabilities {
    var capabilities: AgentCapabilities = agent == .pi ? [.images, .retry, .rename] : agent == .agy ? .images : [.images, .rename]
    if model?.acceptsImages == false { capabilities.remove(.images) }
    return capabilities
  }
}
