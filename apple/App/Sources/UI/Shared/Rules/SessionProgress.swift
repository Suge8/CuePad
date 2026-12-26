import CueStore
import CueText
import Foundation

nonisolated enum SessionProgress {
    static func note(of session: SessionState, failure: String?) -> String? {
        if let failure { return failure }
        if let progress = line(of: session) { return progress }
        if session.runtimeState == .known(.settled), !session.hasStarted { return String(localized: "等你说第一句") }
        return nil
    }

    /// 停着的照停下时的写：它的 Mac 睡着了，停在哪、问了什么也不变。在干活的要那台 Mac 担保。
    private static func state(of session: SessionState) -> WorkState? {
        session.state.known?.isStopped == true ? session.state.known : session.runtimeState.known
    }

    static func line(of session: SessionState) -> String? {
        switch state(of: session) {
        case .waitingForUser: session.awaited?.line
        case .thinking, .tool: session.detail.flatMap(action) ?? firstLine(session.pendingPrompt).map { String(localized: "正在处理：\($0)") }
        case .delegating: SubagentLine.of(session.runtimeSubagents) ?? firstLine(session.detail)
        case .compacting, .reviewing: nil
        case .error: firstLine(session.detail)
        case .settled, .ended, .interrupted, nil: session.lastReply.flatMap(MarkdownBlock.firstSentence)
        }
    }

    /// 看板上在跑的一行写它此刻在做什么：手上的那一步，没有就是状态那几个字。
    static func doing(_ session: SessionState, shown: SessionShown) -> String {
        switch state(of: session) {
        case .thinking, .tool: session.detail.flatMap(action) ?? shown.label
        case .delegating: SubagentLine.of(session.runtimeSubagents) ?? shown.label
        default: shown.label
        }
    }

    static func said(of session: SessionState) -> String? {
        switch state(of: session) {
        case .thinking, .tool, .compacting, .reviewing: firstLine(session.pendingPrompt)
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
