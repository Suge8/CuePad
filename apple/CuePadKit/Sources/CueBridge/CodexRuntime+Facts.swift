#if os(macOS)
import CueStore
import Foundation

extension CodexRuntime {
    /// 全局规则读 `AGENTS.override.md`，没有时读 `AGENTS.md`（官方文档 agents-md，0.167 的 codex-home instructions）。
    nonisolated public static let facts = AgentFacts(
        command: "codex", homeVariable: "CODEX_HOME", installScript: "curl -fsSL https://chatgpt.com/codex/install.sh | sh", installDirectory: ".local/bin",
        login: .arguments(["login"]), setsHome: true,
        sessionFiles: SessionFileFormat(ingest: CodexHistory.ingest, depth: 4, naming: .idSuffix, sidecar: CodexHistory.sidecar) {
            $0.home(of: .codex).appending(path: "sessions", directoryHint: .isDirectory)
        },
        releasesIdleHosted: true, probe: askCodex, brain: { CodexBrain() }, projectFolder: ".codex", resume: { id, _ in ["resume", id] }, selfManagedSkills: ".system",
        globalReads: ["AGENTS.override.md", "AGENTS.md"], compactsAt: compactsAt)

    /// 配置里的 `model_auto_compact_token_limit` 与窗口的九成取小（openai_models.rs）。模型自带的上限 app-server 不报，没配时按九成。
    nonisolated private static func compactsAt(_ window: Int, _ model: ModelKey?, _ paths: AgentPaths) -> Int? {
        let configured = AgentSettings.tomlInt(paths.home(of: .codex).appending(path: "config.toml"), table: nil, key: "model_auto_compact_token_limit")
        return min(configured ?? .max, window * 9 / 10)
    }

    /// `codex app-server` 不开线程（不落会话、不跑钩子）：`getAuthStatus` 没有登录方式且要 OpenAI 登录是没登录（只读本机的登录；
    /// 否决 `account/read`：它要联网查工作区，断网或刚醒时超时就成了没登录）；默认是用户配置的模型（`config/read` 的 `model`），
    /// 没配是 `model/list` 里标了 `isDefault` 的那个。
    private static func askCodex(_ executable: URL, _ probe: AgentProbe) async throws -> MacAgent? {
        let environment = probe.paths.launchEnvironment(of: .codex)
        let rpc = try await CodexRPC.launch(executable, environment: probe.locator.environment(launching: executable, overrides: environment))
        return try await withStopped(rpc, stop: { await $0.shutdown() }, models)
    }

    private static func models(_ rpc: CodexRPC) async throws -> MacAgent? {
        let auth = try await rpc.call("getAuthStatus", ["includeToken": false, "refreshToken": false])
        let method = auth["authMethod"]?.string
        guard method != nil || auth["requiresOpenaiAuth"]?.bool == false else { return nil }
        let configured = try await rpc.call("config/read", [:])["config"]?["model"]?.string
        let models = try await CodexModel.list(rpc)
        let model = (configured ?? models.first(where: \.isDefault)?.id).map { ModelKey(provider: CodexModel.provider, id: $0) }
        return MacAgent(kind: .codex, model: model, models: models.map { $0.option(on: method == "chatgpt" ? AgentKind.codex.quotaAccount : ModelAccount(kind: .apiKey)) })
    }
}
#endif
