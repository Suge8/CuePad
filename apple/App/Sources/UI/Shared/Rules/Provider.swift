import CueStore
import SwiftUI

nonisolated struct Provider: Equatable, Identifiable {
    let id: String
    let name: String
    let mark: BrandMark?
    var account: String { ModelProvider.account(id) ?? name }

    init(id: String) {
        self.id = id
        guard let known = Self.known[id.lowercased()] else {
            (name, mark) = (id.prefix(1).uppercased() + id.dropFirst(), nil)
            return
        }
        (name, mark) = known
    }

    private static let known: [String: (name: String, mark: BrandMark)] = [
        "anthropic": ("Anthropic", .claude),
        "openai": ("OpenAI", .openai),
        "openai-codex": ("OpenAI Codex", .codex),
        "claude": ("Anthropic", .claude),
        "codex": ("OpenAI", .codex),
        "grok": ("xAI", .grok),
        "agy": ("Google", .antigravity),
        "google": ("Google", .gemini),
        "google-vertex": ("Google Vertex", .gemini),
        "xai": ("xAI", .grok),
        "deepseek": ("DeepSeek", .deepseek),
        "deepseek-official": ("DeepSeek", .deepseek),
        "deepseek-account": ("DeepSeek", .deepseek),
        "kimi-coding": ("Kimi", .kimi),
        "moonshotai": ("Moonshot AI", .kimi),
        "moonshotai-cn": ("Moonshot AI", .kimi),
        "xiaomi": ("Xiaomi MiMo", .mimo),
        "xiaomi-token-plan-cn": ("Xiaomi MiMo", .mimo),
        "openrouter": ("OpenRouter", .openrouter),
        "opencode": ("OpenCode", .opencode),
        "opencode-go": ("OpenCode", .opencode),
    ]
}

nonisolated extension BrandMark {
    /// 模型的标志：按模型家族，从模型 id 与显示名认（经 OpenRouter、OpenCode 转发的 `anthropic/claude-…`、`google/gemini-…` 也认得）；
    /// 认不出家族时退到提供方的标志，再认不出为 nil（不带标志）。
    static func model(id: String, name: String = "", provider: String?) -> BrandMark? {
        let words = "\(id) \(name)".lowercased().split { !$0.isLetter && !$0.isNumber }
        for family in families where words.contains(where: { word in family.prefixes.contains { word.hasPrefix($0) } }) { return family.mark }
        // o1、o3 这类：o 跟数字（不用正则字面量，它每次求值都重新编译）
        if words.contains(where: { $0.count > 1 && $0.first == "o" && $0.dropFirst().allSatisfy(\.isWholeNumber) }) { return .openai }
        return provider.flatMap { Provider(id: $0).mark }
    }

    static func model(_ option: ModelOption) -> BrandMark? {
        model(id: option.key.id, name: option.name, provider: option.key.provider)
    }

    static func model(reference: String) -> BrandMark? {
        let slash = reference.firstIndex(of: "/")
        return model(id: reference, provider: slash.map { String(reference[..<$0]) })
    }

    /// 模型家族：名字里有一个词（按字母数字切开）以它开头就算。Claude Code 的模型 id 只写 opus、sonnet、haiku；
    /// OpenAI 另有 o 系列（o3、o4-mini，整个词是 o 加数字，写在 `model` 里）。
    private static let families: [(mark: BrandMark, prefixes: [String])] = [
        (.claude, ["claude", "opus", "sonnet", "haiku"]),
        (.openai, ["gpt", "chatgpt"]),
        (.gemini, ["gemini"]),
        (.grok, ["grok"]),
        (.deepseek, ["deepseek"]),
        (.kimi, ["kimi", "moonshot"]),
        (.mimo, ["mimo"]),
    ]
}

nonisolated enum ModelName {
    static func short(_ model: String) -> String {
        let id = model.split(separator: "/").last.map(String.init) ?? model
        let name = id.replacing(/^(?i:claude)[\s\-]+/, with: "").replacing(/[\s\-]\d{8}$/, with: "")
        return name.isEmpty ? model : name
    }

    static func short(_ model: ModelOption) -> String { short(model.displayName) }
}

nonisolated extension ModelOption {
    var displayName: String { name.isEmpty ? key.id : name }
}
