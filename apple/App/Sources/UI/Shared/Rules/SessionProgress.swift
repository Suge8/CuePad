import CueStore
import CueText
import Foundation

nonisolated enum SessionProgress {
    static func note(of session: SessionState, failure: String?) -> String? {
        if let failure { return failure }
        if let progress = line(of: session) { return progress }
        if session.runtimeState == .known(.settled), !session.hasStarted { return String(localized: "等你发消息") }
        return nil
    }

    static func line(of session: SessionState) -> String? {
        switch session.state.known {
        case .waitingForUser: session.awaited?.line
        case .thinking, .tool: session.detail.flatMap(action) ?? firstLine(session.pendingPrompt).map { String(localized: "正在处理：\($0)") }
        case .delegating: SubagentLine.of(session.runtimeSubagents) ?? firstLine(session.detail)
        case .compacting, .reviewing: nil
        case .error: firstLine(session.detail)
        case .settled, .ended, .interrupted, nil: session.lastReply.flatMap(MarkdownBlock.firstSentence)
        }
    }

    static func said(of session: SessionState) -> String? {
        // 断在源头的停在原处：写它停下前在做的，不写报错
        if session.halt != nil { return session.progress ?? firstLine(session.pendingPrompt ?? session.lastPrompt) }
        return switch session.state.known {
        case .thinking, .tool, .compacting, .reviewing: session.progress ?? firstLine(session.pendingPrompt)
        case .delegating: SubagentLine.of(session.runtimeSubagents) ?? firstLine(session.pendingPrompt)
        case .waitingForUser, .error, .settled, .ended, .interrupted, nil: line(of: session)
        }
    }

    static func action(_ detail: String) -> String? {
        parts(detail).map { [$0.verb, $0.target].compactMap(\.self).joined(separator: " ") }
    }

    static func parts(_ detail: String) -> (verb: String, target: String?)? {
        let parts = detail.split(separator: SessionState.detailSeparator, maxSplits: 1).map(String.init)
        guard let tool = parts.first, !tool.isEmpty else { return nil }
        let verb = switch ChatMessage.Tools.Kind(tool: tool) {
        case .command: String(localized: "运行")
        case .read: String(localized: "读取")
        case .edit: String(localized: "修改")
        case .search: String(localized: "查找")
        default: tool
        }
        return (verb, parts.count > 1 ? parts[1] : nil)
    }

    static func firstLine(_ text: String?) -> String? {
        text.flatMap(MarkdownBlock.firstPlainLine)
    }

    /// 开工交给它的话以任务名打头，卡上已经写着名字：去掉那一截，只剩名字时没有这一行。
    static func line(_ said: String, after title: String) -> String? {
        guard !title.isEmpty, said.hasPrefix(title) else { return said }
        let rest = said.dropFirst(title.count)
        guard let next = rest.first else { return nil }
        return next.isWhitespace ? rest.trimmingCharacters(in: .whitespaces) : said
    }

    static func gist(_ text: String) -> String {
        var line = Substring(firstLine(text) ?? "")
        if let colon = line.firstIndex(where: { "：:".contains($0) }), line.distance(from: line.startIndex, to: colon) <= gistLabel {
            let rest = line[line.index(after: colon)...].drop { $0.isWhitespace }
            if !rest.isEmpty { line = rest }
        }
        let clause = line.prefix { !"，,。；;：:！？!?".contains($0) }.trimmingCharacters(in: .whitespaces)
        return (clause.isEmpty ? String(line) : clause).clipped(gistLimit)
    }

    static let gistLimit = 20
    private static let gistLabel = 12
}
