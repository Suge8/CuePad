#if os(macOS)
import CueStore
import Foundation

extension ClaudeCodeRuntime {
    /// 最低 2.1.169：从这版起 stream-json 报带标识的话被哪一轮收下（`command_lifecycle` 的 `command_uuid`），大脑据此报 `received`（2.1.168 没有）；
    /// 全局规则读配置目录里的 `CLAUDE.md` 与 `rules/` 下每一份（2.1.318 实测，配置目录换了位置、链接都照读），共享的那份链成 `rules/AGENTS.md`。
    /// 不链成 `CLAUDE.md`：它往上找项目规则时把 `~/.claude/CLAUDE.md` 当成 ~ 这一层的 CLAUDE.md，有它在 ~ 下各项目的 AGENTS.md 就都不读了（实测）。
    /// 配置目录里的 `AGENTS.md` 它按目录层级读：在 ~ 下干活、一路没有 CLAUDE.md 时当 ~ 这一层的项目规则读到。项目都在 ~ 下，
    /// 所以这份对所有项目生效，页面当全局规则列、整理时并进共享那份（`AgentLibraryPlaces.globalFiles`）。
    nonisolated public static let facts = AgentFacts(
        command: "claude", homeVariable: "CLAUDE_CONFIG_DIR", minimumVersion: AgentVersion(2, 1, 169),
        installScript: "curl -fsSL https://claude.ai/install.sh | bash", installDirectory: ".local/bin",
        login: .arguments(["auth", "login"]), awayLogin: AwayLogin(arguments: ["auth", "login"], returnsCode: true),
        sessionFiles: SessionFileFormat(ingest: ClaudeHistory.ingest, tokens: .claude, depth: 2, naming: .id) {
            $0.home(of: .claudeCode).appending(path: "projects", directoryHint: .isDirectory)
        },
        releasesIdleHosted: true, probe: askClaude, brain: { ClaudeHostedSession(timing: .system) }, smallModel: "haiku", sharedSkills: .none, projectFolder: ".claude", resume: resumeArguments, selfManagedSkills: "synced",
        instructionsFile: "rules/AGENTS.md", globalReads: ["CLAUDE.md", "rules/AGENTS.md"], readsFirstOnly: false)

    nonisolated static let resumeArguments: AgentFacts.Resume = { id, _ in ["--resume", id] }

    /// 托管会话的权限模式（同终端里 Claude Code 的内置默认）。
    nonisolated static let hostedMode = "auto"
    /// 这一步（`system/permission_denied`）被拒，是因为 auto 模式的安全检查在这个会话里不跑。
    /// 2.1.332 起这个检查只在 Anthropic 的服务端跑，模型地址是不转它的网关（自建网关、`ANTHROPIC_BASE_URL`）时，要检查的每一步（Bash 等）都拒，
    /// 带专给宿主程序认的原因码（`decision_reason_code`）。2.1.347 起只读、但带 `$`、方括号这类写法的命令也要检查，拒它时没有码，只能认原话（2.1.358 实测）。
    /// 起会话时看不出会不会这样：`initialize` 不说（官方地址与网关逐字段相同，`supportsAutoMode` 都是 true），转发它的网关照样能用 auto，
    /// 拒过之后检查还可能回来；所以照它逐条报的换，不按模型地址猜。
    nonisolated static func refusedUnchecked(_ denial: JSONValue) -> Bool {
        denial["decision_reason_code"]?.string == "auto_mode_no_check_in_session"
            || denial["message"]?.string?.hasPrefix("This app must approve shell commands") == true
    }
    /// 那时换成的模式（`set_permission_mode`）：要批准的每一步经 `--permission-prompt-tool stdio` 问宿主，不再拒。
    nonisolated static let askingMode = "default"

    /// stream-json 不存会话、关掉钩子、不起 MCP 服务，控制请求 `initialize` 给模型清单，
    /// 其中的 `account` 没有令牌也没有 API 密钥是没登录；`get_settings` 的 `applied.model` 是按用户配置解析出的实际模型。默认落到清单
    /// （`ClaudeCode.models`）里解析出同一个模型的第一项（`opus` 这样的别名排在完整 id 前面），对不上时只有 id。
    private static func askClaude(_ executable: URL, _ probe: AgentProbe) async throws -> MacAgent? {
        let arguments = [
            "-p", "--no-session-persistence", "--settings", #"{"disableAllHooks":true}"#, "--strict-mcp-config", "--disable-slash-commands",
        ]
        let stream = try await ClaudeStream(
            executable: executable, arguments: arguments, directory: FileManager.default.temporaryDirectory,
            environment: probe.locator.environment(launching: executable, overrides: probe.paths.launchEnvironment(of: .claudeCode)))
        return try await withStopped(stream, stop: { await $0.process.stop() }, models)
    }

    private static func models(_ stream: ClaudeStream) async throws -> MacAgent? {
        let info = try await stream.request(["subtype": "initialize"])
        let account = info["account"]
        let signedIn = account?["tokenSource"]?.string != "none" || account?["apiKeySource"]?.string != nil
            || account?["apiProvider"]?.string != "firstParty"
        guard signedIn else { return nil }
        let applied = try await stream.request(["subtype": "get_settings"])["applied"]?["model"]?.string
        let offered = ClaudeCode.models(in: info)
        let model = applied.map { ClaudeCode.model($0).key }.map { offered.option($0)?.key ?? $0 }
        return MacAgent(kind: .claudeCode, model: model, models: offered)
    }
}
#endif
