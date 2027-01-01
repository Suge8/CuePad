import Foundation

extension AgentKind {
  /// 话里点名这一家写的字（`@Codex`），不分大小写。
  public var handle: String {
    switch self {
    case .pi: "Pi"
    case .claudeCode: "Claude"
    case .codex: "Codex"
    case .opencode: "OpenCode"
    case .grok: "Grok"
    case .dsh: "DeepSeek"
    case .agy: "Antigravity"
    }
  }

  public init?(handle: String) {
    guard let kind = Self.allCases.first(where: { $0.handle.caseInsensitiveCompare(handle) == .orderedSame }) else { return nil }
    self = kind
  }
}

/// 话里点名的 Agent（`@Codex`）：他点了名，做这句话的会话才能叫它来帮忙（`CueStore.call`）。
/// 邮箱、网址、包名（`me@codex.com`、`x.com/@codex`、`@pi/core`）与代码里的（前面紧挨反引号）不算；以 / 开头的整句也不算：
/// 模板把名字后面的都当参数，怎么叫的那一行会混进去。
public enum AgentMention {
  public static func all(in text: String) -> [(range: Range<String.Index>, agent: AgentKind)] {
    guard text.contains("@"), !text.hasPrefix("/") else { return [] }
    let pattern = /(?:^|[^A-Za-z0-9._%+\-\/`@])(@(pi|claude|codex|opencode|grok|deepseek|antigravity))(?![A-Za-z0-9_\/\-]|\.[A-Za-z0-9])/.ignoresCase()
    return text.matches(of: pattern).compactMap { match in
      let (_, name, handle) = match.output
      return AgentKind(handle: String(handle)).map { (name.startIndex..<name.endIndex, $0) }
    }
  }

  /// 点到的几家，按先后，不重复。
  public static func agents(in text: String) -> [AgentKind] {
    all(in: text).reduce(into: []) { agents, mention in if !agents.contains(mention.agent) { agents.append(mention.agent) } }
  }
}
