#if DEBUG
import CueStore
import CueText
import Foundation

extension DebugScene {
    static func model(_ provider: String, _ id: String, _ name: String, _ levels: [ThinkingLevel], supportsFast: Bool = false) -> ModelOption {
        ModelOption(key: ModelKey(provider: provider, id: id), name: name, thinkingLevels: levels, supportsFast: supportsFast)
    }

    /// Codex、Claude Code、Grok Build 与 Antigravity 是它们自己报的清单，照钉住版本的真 Agent 报的：Codex 的 `model/list`（GPT 系，`ultra` 不是 CuePad 认识的档，不列）、Claude Code 的 `initialize`（Claude 系）、Grok Build 握手报的模型与 Antigravity 开会话报的配置项（免费档一个模型），提供方是这一家（`AgentKind.modelProvider`），与真会话上报的一样。OpenCode 的经 OpenRouter 转发（id 形如 `anthropic/claude-…`，标志按模型家族认）。
    static func demoModels(for agent: AgentKind?, fast: Bool? = nil) -> ModelState {
        func listed(_ models: [ModelOption], current: Int, thinking: ThinkingLevel) -> ModelState {
            ModelState(model: models[current], thinking: .known(thinking), fast: fast, models: models)
        }
        let levels: [ThinkingLevel] = [.low, .medium, .high, .xhigh, .max]
        switch agent {
        case .opencode:
            return listed([
                model("openrouter", "anthropic/claude-sonnet-5", "Claude Sonnet 5", [.low, .medium, .high]),
                model("openrouter", "google/gemini-3-pro", "Gemini 3 Pro", [.low, .high]),
                model("openrouter", "qwen/qwen3-coder", "Qwen3 Coder", [.off]),
            ], current: 0, thinking: .medium)
        case .codex:
            let provider = AgentKind.codex.modelProvider ?? ""
            return listed([
                model(provider, "gpt-6.1-sol", "GPT-6.1-Sol", levels, supportsFast: true), model(provider, "gpt-6-astra", "GPT-6-Astra", levels, supportsFast: true),
                model(provider, "gpt-6-sol", "GPT-6-Sol", levels), model(provider, "gpt-6-luna", "GPT-6-Luna", levels),
                model(provider, "gpt-5.6-terra", "GPT-5.6-Terra", levels),
            ], current: 0, thinking: .medium)
        case .claudeCode:
            let provider = AgentKind.claudeCode.modelProvider ?? ""
            return listed([
                model(provider, "default", "Default (recommended)", levels), model(provider, "opus", "Opus", levels),
                model(provider, "fable", "Fable", levels), model(provider, "sonnet", "Sonnet", levels), model(provider, "haiku", "Haiku", levels),
            ], current: 1, thinking: .high)
        case .grok:
            let provider = AgentKind.grok.modelProvider ?? ""
            let efforts: [ThinkingLevel] = [.low, .medium, .high, .xhigh]
            return listed([model(provider, "grok-4.6", "Grok 4.6", efforts), model(provider, "grok-4.5", "Grok 4.5", efforts)], current: 0, thinking: .high)
        case .agy:
            let provider = AgentKind.agy.modelProvider ?? ""
            return listed([model(provider, "gemini-4-hydrogen", "Gemini 4 Hydrogen", [.low, .medium, .high, .xhigh])], current: 0, thinking: .high)
        case .dsh:
            return listed([
                model("deepseek-official", "deepseek-flash", "DeepSeek-V4.1-Flash", [.off, .low, .high, .max]),
                model("deepseek-official", "deepseek-v4-pro", "DeepSeek-V4-Pro", [.off, .low, .high, .max]),
            ], current: 1, thinking: .high)
        case .pi, nil:
            return demoModels
        }
    }

    static let demoModels: ModelState = {
        var opus = model("anthropic", "claude-opus-5-5-20260901", "Claude Opus 5.5", [.low, .medium, .high, .max])
        opus.account = ModelAccount(kind: .oauth, scope: "demo-anthropic")
        return ModelState(model: opus, thinking: .known(.medium), models: [
            opus,
            model("anthropic", "claude-sonnet-5-20260801", "Claude Sonnet 5", [.off, .low, .medium, .high]),
            model("openai-codex", "gpt-6-luna", "GPT-6 Luna", [.off, .low, .high]),
            model("xai", "grok-5", "Grok 5", [.low, .high]),
            model("deepseek", "deepseek-v4", "DeepSeek V4", [.off, .high]),
            model("kimi-coding", "kimi-k3", "Kimi K3", [.off]),
            model("xiaomi", "mimo-v3-pro", "MiMo V3 Pro", [.off, .high]),
            model("lab-proxy", "house-1", "", [.off]),
        ])
    }()

    static let demoCommands = [
        SlashCommand(name: "compact", summary: String(localized: "压缩当前上下文，可附上说明", table: "Demo"), source: .known(.builtin), hint: String(localized: "[说明]", table: "Demo")),
        SlashCommand(name: "name", summary: String(localized: "设置会话名", table: "Demo"), source: .known(.builtin), hint: String(localized: "<名字>", table: "Demo")),
        SlashCommand(name: "model", summary: String(localized: "换模型", table: "Demo"), source: .known(.builtin), hint: String(localized: "<提供方/模型>", table: "Demo")),
        SlashCommand(name: "thinking", summary: String(localized: "设置思考强度", table: "Demo"), source: .known(.builtin), hint: String(localized: "<强度>", table: "Demo")),
        SlashCommand(name: "new", summary: String(localized: "开一个新会话", table: "Demo"), source: .known(.builtin)),
        SlashCommand(name: "clone", summary: String(localized: "在当前位置复制出一个新会话", table: "Demo"), source: .known(.builtin)),
        SlashCommand(name: "reload", summary: String(localized: "重新载入扩展、skill、提示词模板与上下文文件", table: "Demo"), source: .known(.builtin)),
        SlashCommand(name: "plan", summary: String(localized: "先列计划，确认后再动手", table: "Demo"), source: .known(.extension)),
        SlashCommand(name: "review", summary: String(localized: "审查当前分支的改动", table: "Demo"), source: .known(.prompt)),
        SlashCommand(name: "changelog", summary: String(localized: "按提交记录写更新说明", table: "Demo"), source: .known(.prompt)),
        SlashCommand(name: "skill:deploy", summary: String(localized: "按清单检查并部署到生产", table: "Demo"), source: .known(.skill)),
        SlashCommand(name: "skill:frontend-design", summary: String(localized: "做界面时先定视觉方向与密度", table: "Demo"), source: .known(.skill)),
    ]

    static func demoCommands(for agent: AgentKind?) -> [SlashCommand] {
        let names: Set<String>? = switch agent {
        case .codex: ["compact", "name", "model", "skill:deploy", "skill:frontend-design"]
        case .opencode: ["compact", "review", "changelog"]
        case .dsh, .agy: ["compact", "plan"]
        case .pi, .claudeCode, .grok, nil: nil
        }
        return names.map { names in demoCommands.filter { names.contains($0.name) } } ?? demoCommands
    }

    static let demoContexts: [String: ContextUsage] = [
        "atlas": ContextUsage(tokens: 172_000, window: 200_000, compactAt: 180_000),
        "homepage": ContextUsage(tokens: 31_000, window: 200_000, compactAt: 180_000),
        "cuepad": ContextUsage(tokens: 96_000, window: 200_000, compactAt: 180_000),
        "rename": ContextUsage(tokens: 188_000, window: 200_000, compactAt: 200_000),
        "billing": ContextUsage(tokens: nil, window: 200_000),
    ]

    /// Mac 上给 `-CuePadHost bare` 时本机是一家都不能用的那台（看 + 的悬停与表单里的原因）；本机的记录会被它自己的探测改写成隔离目录里真实的样子。
    static func seedMacAgents(_ services: AppServices) async throws {
        func agent(_ kind: AgentKind) -> MacAgent {
            let state = demoModels(for: kind)
            return MacAgent(kind: kind, model: state.model?.key, models: state.models)
        }
        let full = [agent(.pi), agent(.claudeCode), agent(.codex), agent(.agy)]
        let bare = [MacAgentProblem(kind: .pi, reason: .notLoggedIn)] + [.claudeCode, .codex].map { MacAgentProblem(kind: $0, reason: .notInstalled) }
        let store = services.store
        _ = try await store.recordMacAgents(host: "demo-mac", name: "Mac Studio", full)
        _ = try await store.recordMacAgents(host: "demo-mini", name: "Mac mini", [agent(.claudeCode), agent(.codex)])
        _ = try await store.recordMacAgents(host: "demo-air", name: "MacBook Air", [], problems: bare)
        #if os(macOS)
        let local = services.hostID
        _ = try await store.recordMacAgents(
            host: local, name: String(localized: "这台 Mac", table: "Demo"), local == "mac-bare" ? [] : full, problems: local == "mac-bare" ? bare : [])
        #endif
    }

    static let demoAgents: [String: AgentKind] = ["scratch": .codex, "cuepad": .claudeCode, "homepage": .codex, "billing": .opencode, "weekly": .claudeCode]
}
#endif
