import CueStore
import Foundation

nonisolated enum Slash {
    static func matches(_ text: String, in commands: [SlashCommand]) -> [SlashCommand]? {
        guard text.hasPrefix("/"), !text.contains(where: { $0.isWhitespace }) else { return nil }
        let query = String(text.dropFirst()).lowercased()
        let ranked = commands.enumerated().compactMap { index, command -> (rank: Int, source: Int, index: Int, command: SlashCommand)? in
            guard let rank = rank(command, query: query) else { return nil }
            return (rank, order(command.source), index, command)
        }
        return ranked.sorted { ($0.rank, $0.source, $0.index) < ($1.rank, $1.source, $1.index) }.map { $0.command }
    }

    private static func rank(_ command: SlashCommand, query: String) -> Int? {
        guard !query.isEmpty else { return 0 }
        let name = command.name.lowercased()
        if name.hasPrefix(query) { return 0 }
        if name.contains(query) { return 1 }
        if command.summary?.lowercased().contains(query) == true { return 2 }
        return nil
    }

    private static func order(_ source: Open<CommandSource>) -> Int {
        switch source {
        case .known(.builtin): 0
        case .known(.extension): 1
        case .known(.prompt): 2
        case .known(.skill): 3
        case .unknown: 4
        }
    }

    static func insertion(for command: SlashCommand) -> String { "/\(command.name) " }

    @MainActor static func line(of draft: ComposerDraft, in commands: [SlashCommand], agent: Open<AgentKind>) -> String? {
        let start = draft.text.drop { $0.isWhitespace }
        guard start.hasPrefix("/"), !draft.hasFiles else { return nil }
        let name = start.dropFirst().prefix { !$0.isWhitespace }
        guard commands.contains(where: { $0.name == name && !speaks($0, agent: agent) }) else { return nil }
        return invocation(start, then: draft.attachments.map(\.content))
    }

    /// 草稿是用模板或技能说的一句（清单里 `speaks` 的那些）时它的存储格式正文：Agent 只认开头的 `/名字`，所以你打的那行排最前，
    /// 带上的卡片与批注接在后面当参数（`invocation`），附件在最后。不是时为 nil（按 `ComposerDraft.stored` 发）。
    @MainActor static func said(_ draft: ComposerDraft, in commands: [SlashCommand], agent: Open<AgentKind>) -> String? {
        let start = draft.text.drop { $0.isWhitespace }
        guard start.hasPrefix("/") else { return nil }
        let name = start.dropFirst().prefix { !$0.isWhitespace }
        guard commands.contains(where: { $0.name == name && speaks($0, agent: agent) }) else { return nil }
        return StoredBody.make(text: invocation(start, then: draft.attachments.map(\.content) + [ReplyNote.message(draft.notes, said: "")]), files: draft.files)
    }

    /// `/名字` 后紧跟一个空格，再接你打的参数与 `more`（各成一段）：Pi 认扩展命令与技能的名字只到第一个空格，
    /// 名字后直接换行会把参数并进名字里，认不出就当普通文字交给模型。
    private static func invocation(_ typed: Substring, then more: [String]) -> String {
        let name = typed.prefix { !$0.isWhitespace }
        let arguments = typed.dropFirst(name.count).trimmingCharacters(in: .whitespacesAndNewlines)
        let rest = ([arguments] + more).filter { !$0.isEmpty }.joined(separator: "\n\n")
        return rest.isEmpty ? String(name) : "\(name) \(rest)"
    }

    /// 这条命令是你说的话：提示词模板与技能，且这家说话时能把它连同请求 id 交出——Pi 由桥扩展展开（`expandPromptTemplates`），
    /// Codex 在 `CodexRuntime` 里认 `skill:`。OpenCode 的命令端点不收消息 id（展开出的那条认不回请求，气泡会一直挂着），
    /// 它的模板仍是命令，以端点执行完的回执为送达；Claude Code、Grok Build、dsh 报的命令都是内置。
    static func speaks(_ command: SlashCommand, agent: Open<AgentKind>) -> Bool {
        guard agent != .known(.opencode) else { return false }
        return command.source == .known(.prompt) || command.source == .known(.skill)
    }
}

/// 刚压缩过、Pi 在下次回答前不知道已用多少时没有读数（`init?` 给 nil）：界面不画这颗胶囊，一道短横或"未知"读着像减号、像控件。
/// 紧不紧按离自动压缩线走了几成算（没有线时按窗口的边）：过了线 Agent 自己就压缩了，线才是这一段的尽头。
nonisolated struct ContextMeter: Equatable {
    static let compactFraction = 0.8
    static let overshoot = 0.05

    let fraction: Double
    let compactsAt: Double?

    init?(_ usage: ContextUsage) {
        guard let fraction = usage.fraction else { return nil }
        self.fraction = fraction
        compactsAt = usage.compactAt.flatMap { $0 > 0 ? min(1, Double($0) / Double(usage.window)) : nil }
            .flatMap { fraction <= $0 + Self.overshoot ? $0 : nil }
    }

    var mark: Double? { compactsAt.flatMap { $0 < 0.995 ? $0 : nil } }

    var level: UsageLevel { UsageLevel(used: fraction / (compactsAt ?? 1)) }

    var suggestsCompact: Bool { fraction / (compactsAt ?? 1) >= Self.compactFraction }

    var compactLine: String? {
        guard let compactsAt else { return nil }
        guard mark != nil else { return String(localized: "用满时自动压缩") }
        let left = max(1, Int(((compactsAt - fraction) * 100).rounded()))
        return fraction < compactsAt ? String(localized: "再用约 \(left)% 自动压缩") : String(localized: "即将自动压缩")
    }

    var used: Int { Int((fraction * 100).rounded()) }

    var percent: String { "\(used)%" }

    var help: Dotted { Dotted(String(localized: "上下文")) + summary + Dotted(compactLine) }

    var summary: Dotted { Dotted(String(localized: "已用 \(used)%"), String(localized: "剩 \(100 - used)%")) }
}

nonisolated extension SessionState {
    /// 值得在列表与看板上提一句的读数：宽裕的不提；休眠的不提，库里留着的是它睡前的数，醒来才用得上。
    var notableContext: ContextMeter? {
        guard state != .known(.ended), let meter = context.flatMap(ContextMeter.init), meter.level != .roomy else { return nil }
        return meter
    }
}
