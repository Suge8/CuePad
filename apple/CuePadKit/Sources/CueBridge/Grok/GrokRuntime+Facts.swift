#if os(macOS)
import CueStore
import Foundation

extension GrokRuntime {
    /// 官方脚本装进 `~/.grok/bin`，自带 `grok update` 升级。要的版本是验过 ACP 用法（`_meta.agentProfile`、`_x.ai/interject`）的最旧一版。
    /// 技能：除了自己的 `skills`，也递归读几家共读的 `~/.agents/skills`（`SharedSkills.recursive`）与 Claude Code 的 `~/.claude/skills`（按名字去重，见它的文档 08-skills）；
    /// 全局规则是自己目录下的 `AGENTS.md`（文档 12-project-rules），链到共享的那份；另在哪都读 `~/.claude` 里的 `CLAUDE.md`、`AGENTS.md` 与 `rules/`
    /// （1.0.70 实测，认字面的 ~/.claude、不看 CLAUDE_CONFIG_DIR；同一份内容只放一次）。
    nonisolated public static let facts = AgentFacts(
        command: "grok", homeVariable: "GROK_HOME", minimumVersion: AgentVersion(1, 0, 52),
        installScript: "curl -fsSL https://x.ai/cli/install.sh | bash", installDirectory: ".grok/bin", upgradeCommand: "grok update", login: .arguments(["login"]), awayLogin: AwayLogin(arguments: ["login", "--device-auth"]), setsHome: true,
        sessionFiles: SessionFileFormat(ingest: GrokHistory.ingest, tokens: .grok, depth: 3, naming: .inDirectory(file: GrokHistory.fileName, cwdInPath: true),
            sidecar: GrokHistory.sidecar) {
            $0.home(of: .grok).appending(path: "sessions", directoryHint: .isDirectory)
        },
        releasesIdleHosted: true, probe: ask, brain: { ACPSession(dialect: GrokDialect()) }, projectFolder: ".grok", resume: { id, _ in ["--resume", id] }, compactsAt: compactsAt)

    /// 用到窗口的 `[session] auto_compact_threshold_percent`（缺省 85）就压缩（官方文档 settings reference）。
    nonisolated private static func compactsAt(_ window: Int, _ paths: AgentPaths) -> Int? {
        let percent = AgentSettings.tomlInt(paths.home(of: .grok).appending(path: "config.toml"), table: "session", key: "auto_compact_threshold_percent")
        return window * (percent.flatMap { (1...100).contains($0) ? $0 : nil } ?? 85) / 100
    }

    /// 起 ACP 服务、只握手（不开会话、不落记录）：握手的 `_meta` 里有默认的登录方式（没有就是没登录：没有登录过的凭据、也没有 API 密钥）
    /// 与模型清单（`modelState`：默认模型、每个模型能用的思考强度）。
    private static func ask(_ executable: URL, _ probe: AgentProbe) async throws -> MacAgent? {
        let environment = probe.locator.environment(
            launching: executable, overrides: probe.paths.launchEnvironment(of: .grok))
        let connection = try await ACPConnection.launch(executable, GrokDialect().arguments, environment: environment)
        let meta = connection.agent["_meta"]
        await connection.shutdown()
        guard meta?["defaultAuthMethodId"]?.string != nil, let state = meta?["modelState"] else { return nil }
        let models = (state["availableModels"]?.array ?? []).compactMap { model -> ModelOption? in
            guard let id = model["modelId"]?.string else { return nil }
            let levels = (model["_meta"]?["reasoningEfforts"]?.array ?? []).compactMap { $0["value"]?.string.flatMap(ThinkingLevel.init(rawValue:)) }
            return ModelOption(key: ModelKey(provider: AgentKind.grok.rawValue, id: id), name: model["name"]?.string ?? id, thinkingLevels: levels, account: AgentKind.grok.quotaAccount)
        }
        let current = state["currentModelId"]?.string.map { ModelKey(provider: AgentKind.grok.rawValue, id: $0) }
        return MacAgent(kind: .grok, model: current, models: models)
    }
}
#endif
