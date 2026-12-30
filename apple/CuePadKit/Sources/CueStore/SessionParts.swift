import Foundation

public enum QuestionKind: String, Sendable, CaseIterable, Codable {
  case confirm
  case select
  case text
}

public struct Question: Sendable, Equatable, StoredJSON {
  public var promptID: String?
  public var kind: Open<QuestionKind>
  public var text: String
  public var options: [String]
  /// 选项的说明，按选项的名字；都没有说明的是 nil，存下的 JSON 里不出这一项（同 `behind`）
  public var notes: [String: String]?
  /// 选择题也能自己填（Agent 本身就给"其他"的：Claude Code 的提问、Codex 带 `isOther` 的、OpenCode 带 `custom` 的）
  public var allowsOther: Bool
  /// 选择题能选几项、再一起交；只能选一项的是 nil，存下的 JSON 里不出这一项（同 `behind`）
  public var multiple: Bool?
  /// 这一问后面还排着几问（Agent 并行调工具时一次来几条批准，一条条问）；没有排着的是 nil，存下的 JSON 里不出这一项，
  /// 不认得它的旧版本照旧读得出这一问
  public var behind: Int?
  /// Agent 一次问几题时这是第几题、一共几题；只问一题的是 nil（同 `behind`）
  public var place: Place?

  public struct Place: Sendable, Equatable, Codable {
    public var number: Int
    public var count: Int

    public init?(_ number: Int, of count: Int) {
      guard count > 1 else { return nil }
      (self.number, self.count) = (number, count)
    }
  }

  public init(
    promptID: String?, kind: Open<QuestionKind>, text: String, options: [String] = [], notes: [String: String] = [:], allowsOther: Bool = false, multiple: Bool = false
  ) {
    self.promptID = promptID
    self.kind = kind
    self.text = text
    var seen: Set<String> = []
    self.options = options.filter { seen.insert($0).inserted }
    self.notes = notes.isEmpty ? nil : notes
    self.allowsOther = allowsOther
    self.multiple = multiple ? true : nil
  }

  public init(
    promptID: String?, kind: QuestionKind, text: String, options: [String] = [], notes: [String: String] = [:], allowsOther: Bool = false, multiple: Bool = false
  ) {
    self.init(promptID: promptID, kind: .known(kind), text: text, options: options, notes: notes, allowsOther: allowsOther, multiple: multiple)
  }

  public var isAnswerable: Bool { promptID != nil && kind.known != nil }

  /// 给 Cue 看、由它在作答时带回的短标识（Agent 给的 `promptID` 有几十个字符）：同一问每次算出来都一样（FNV-1a，不用随进程变的 `hashValue`）。
  public var tag: String? {
    promptID.map { id in
      let hash = id.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
      return String(String(hash, radix: 36).suffix(6))
    }
  }

  public var acceptsText: Bool { kind == .known(.text) || (kind == .known(.select) && allowsOther) }

  /// 点一下就答得出的那几个答案；要写字答的没有。
  public var choices: [AnswerValue] {
    switch kind.known {
    case .confirm: [.confirmed(false), .confirmed(true)]
    case .select: options.map(AnswerValue.option)
    case .text, nil: []
    }
  }

  public init?(stored: String) {
    guard let value = JSONColumn.decode(Self.self, from: stored) else { return nil }
    self = value
  }
}

public enum ThinkingLevel: String, Sendable, CaseIterable, Codable {
  case off, minimal, low, medium, high, xhigh, max

  public func clamped(to supported: [ThinkingLevel]) -> ThinkingLevel {
    guard !supported.isEmpty, !supported.contains(self) else { return self }
    let rank = { (level: ThinkingLevel) in Self.allCases.firstIndex(of: level)! }
    return supported.min { (abs(rank($0) - rank(self)), rank($0)) < (abs(rank($1) - rank(self)), rank($1)) }!
  }
}

public struct ModelKey: Sendable, Hashable, Codable {
  public var provider: String
  public var id: String

  public init(provider: String, id: String) {
    self.provider = provider
    self.id = id
  }
}

public struct PiProof: Sendable, Equatable, Decodable {
  public var provider: String
  public var id: String
  public var account: ModelAccount
  public var at: Date

  public init(provider: String, id: String, account: ModelAccount, at: Date) {
    self.provider = provider
    self.id = id
    self.account = account
    self.at = at
  }

  private enum CodingKeys: String, CodingKey { case provider, id, account, at }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      provider: try c.decode(String.self, forKey: .provider), id: try c.decode(String.self, forKey: .id),
      account: try c.decode(ModelAccount.self, forKey: .account), at: Date(timeIntervalSince1970: try c.decode(Double.self, forKey: .at)))
  }
}

/// 会话可选的一个模型：标识、显示名，它支持的思考强度（不支持思考的只有 `off`；不认识的新强度读出时丢掉），以及能不能看图
/// （`nil` 是 Agent 没报，当作能）。`supportsFast` 与思考档同由运行时上报：Codex 读 `serviceTiers`，Pi 看模型的 Responses API；
/// 从 CuePad 切到不支持的模型会关闭 fast。Claude Code 的现有控制通道未确认能可靠切换，OpenCode 与 Grok Build 本次不接。
/// `resolved` 是别名此刻指的完整 id（Claude Code 的 `sonnet` 报 `claude-sonnet-…`，会话文件里记的是后者），按它认回来（`option(_:)`）。
/// JSON 里 provider、id 与 name 平铺，强度叫 `thinking`、看图叫 `images`。
public struct ModelOption: Sendable, Equatable, Identifiable, Codable {
  public var key: ModelKey
  public var name: String
  public var thinkingLevels: [ThinkingLevel]
  public var acceptsImages: Bool?
  public var account: ModelAccount?
  public var supportsFast: Bool
  public var resolved: String?
  /// 每百万 token 输入加输出的美元价，只拿来比哪个便宜；Agent 不报价的没有
  public var price: Double?
  public var id: ModelKey { key }

  public init(key: ModelKey, name: String, thinkingLevels: [ThinkingLevel], acceptsImages: Bool? = nil, account: ModelAccount? = nil, supportsFast: Bool = false, resolved: String? = nil, price: Double? = nil) {
    self.key = key
    self.name = name
    self.thinkingLevels = thinkingLevels
    self.acceptsImages = acceptsImages
    self.account = account
    self.supportsFast = supportsFast
    self.resolved = resolved
    self.price = price
  }

  private enum CodingKeys: String, CodingKey {
    case provider, id, name
    case thinking, images, account, supportsFast, resolved, price
  }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      key: ModelKey(provider: try c.decode(String.self, forKey: .provider), id: try c.decode(String.self, forKey: .id)),
      name: try c.decode(String.self, forKey: .name),
      thinkingLevels: try c.decode([String].self, forKey: .thinking).compactMap(ThinkingLevel.init(rawValue:)),
      acceptsImages: try c.decodeIfPresent(Bool.self, forKey: .images), account: try c.decodeIfPresent(ModelAccount.self, forKey: .account),
      supportsFast: try c.decodeIfPresent(Bool.self, forKey: .supportsFast) ?? false, resolved: try c.decodeIfPresent(String.self, forKey: .resolved),
      price: try c.decodeIfPresent(Double.self, forKey: .price))
  }

  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(key.provider, forKey: .provider)
    try c.encode(key.id, forKey: .id)
    try c.encode(name, forKey: .name)
    try c.encode(thinkingLevels.map(\.rawValue), forKey: .thinking)
    try c.encodeIfPresent(acceptsImages, forKey: .images)
    try c.encodeIfPresent(account, forKey: .account)
    if supportsFast { try c.encode(true, forKey: .supportsFast) }
    try c.encodeIfPresent(resolved, forKey: .resolved)
    try c.encodeIfPresent(price, forKey: .price)
  }
}

extension [ModelOption] {
  /// 清单里的这个模型：先按 id，再按别名指的完整 id。
  public func option(_ key: ModelKey) -> ModelOption? {
    first { $0.key == key } ?? first { $0.key.provider == key.provider && $0.resolved == key.id }
  }
}

public struct ModelState: Sendable, Equatable {
  public var model: ModelOption?
  public var thinking: Open<ThinkingLevel>?
  public var fast: Bool?
  public var models: [ModelOption]

  public init(model: ModelOption? = nil, thinking: Open<ThinkingLevel>? = nil, fast: Bool? = nil, models: [ModelOption] = []) {
    self.model = model
    self.thinking = thinking
    self.fast = fast
    self.models = models
  }
}

/// 会话的上下文余量：已用 token 与当前模型的上下文窗口（Pi 桥上报；Pi 在压缩后到下一次回答前不知道已用多少，`tokens` 为 nil）。
public struct ContextUsage: Sendable, Equatable, Codable {
  public var tokens: Int?
  public var window: Int
  public var compactAt: Int?

  public init(tokens: Int?, window: Int, compactAt: Int? = nil) {
    self.tokens = tokens
    self.window = window
    self.compactAt = compactAt
  }

  public var fraction: Double? {
    guard let tokens, window > 0 else { return nil }
    return min(1, Double(tokens) / Double(window))
  }
}

/// 斜杠命令的来源：Pi 内置里能在非 TUI 下执行的、扩展命令、提示词模板、skill。
public enum CommandSource: String, Sendable, CaseIterable, Codable {
  case builtin, `extension`, prompt, skill
}

public struct SlashCommand: Sendable, Equatable, Identifiable, Codable {
  public var name: String
  public var summary: String?
  public var source: Open<CommandSource>
  public var hint: String?
  public var id: String { name }

  public init(name: String, summary: String?, source: Open<CommandSource>, hint: String? = nil) {
    self.name = name
    self.summary = summary
    self.source = source
    self.hint = hint
  }
}

public enum SubagentPhase: String, Sendable, CaseIterable, Codable {
  case running, review, paused, done, failed, rejected, interrupted, idle
}

public struct SubagentState: Sendable, Equatable, Codable {
  public var name: String
  public var role: String
  public var phase: Open<SubagentPhase>
  public var action: String
  public var startedAt: Date?
  public var settledAt: Date?
  public var model: String?
  public var progressAt: Date?

  public init(
    name: String, role: String, phase: Open<SubagentPhase>, action: String = "", startedAt: Date? = nil, settledAt: Date? = nil,
    model: String? = nil, progressAt: Date? = nil
  ) {
    self.name = name
    self.role = role
    self.phase = phase
    self.action = action
    self.startedAt = startedAt
    self.settledAt = settledAt
    self.model = model
    self.progressAt = progressAt
  }

  var shape: SubagentState {
    var shape = self
    shape.action = ""
    shape.progressAt = nil
    return shape
  }

  private enum CodingKeys: String, CodingKey {
    case name, role, action, startedAt, settledAt, model, progressAt
    case phase = "state"
  }
}
