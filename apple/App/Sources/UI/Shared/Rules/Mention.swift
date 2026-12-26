import CueStore
import Foundation

/// 输入框里正在打的点名（`@Co`）：末尾那一截从 `@` 起、前面不挨着字母数字（同 `AgentMention`）时，列出对得上的几家。
nonisolated enum Mention {
    private static func typed(_ text: String) -> Range<String.Index>? {
        guard !text.hasPrefix("/"), let at = text.lastIndex(of: "@"), text[text.index(after: at)...].allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        if at > text.startIndex, let before = text[..<at].last, before.isASCII, before.isLetter || before.isNumber || "._%+-/`@".contains(before) { return nil }
        return at..<text.endIndex
    }

    static func matches(_ text: String, in agents: [AgentKind]) -> [AgentKind] {
        guard let range = typed(text) else { return [] }
        let query = text[range].dropFirst().lowercased()
        return agents.filter { $0.handle.lowercased().hasPrefix(query) || $0.name.lowercased().hasPrefix(query) }
    }

    static func inserting(_ agent: AgentKind, into text: String) -> String {
        guard let range = typed(text) else { return text }
        return text[..<range.lowerBound] + "@\(agent.handle) "
    }
}
