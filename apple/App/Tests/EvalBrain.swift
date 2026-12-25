#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

/// 当 Cue 的大脑的真 Agent，用 `CUEPAD_CUE_EVAL_RUNTIME` 选（缺省由 cue-eval.sh 定）：`claude` 是 Claude Code（opus · medium，同用户的 Cue），
/// `pi` 是 Pi（anthropic/claude-sonnet-5-5 · medium，要 API 密钥），`codex` 是 Codex（gpt-6.1-sol · medium）；
/// `CUEPAD_CUE_EVAL_MODEL`、`CUEPAD_CUE_EVAL_EFFORT` 换模型与强度。`launch` 写一个起它的外壳，配置与 HOME 在临时目录，
/// 继承来的 ANTHROPIC_*、XDG_* 清掉，登录在外壳起进程时现取、只进它的环境：
/// - Claude Code 用它自己存在钥匙串里的那条（`ClaudeLogin`），配置目录 `CLAUDE_CONFIG_DIR` 在临时目录（不碰 ~/.claude）；
/// - Codex 的配置目录 `CODEX_HOME` 在临时目录，只拷进 ~/.codex/auth.json（同"陌生人第一次打开"：没有 config.toml）；
/// - Pi 的配置目录 `PI_CODING_AGENT_DIR` 在临时目录，只拷进 ~/.pi/agent/models.json：提供方的地址与密钥写在里面（如 `magpie/claude/claude-sonnet-5-5`），不碰登录；
///   anthropic/ 开头的模型用评测环境里的 `ANTHROPIC_API_KEY`（同样带 TEST_RUNNER_ 前缀传），不借任何订阅登录。
/// 开销从评测这边取：外壳把大脑的 stdout 另存一份到 `usage` 目录（每个大脑进程一个文件，`BrainUsage` 读），
/// 用 bash 的进程替换接 tee 再 exec，大脑仍是外壳这个进程，退出码与流都不变。后台整理记忆的一次性大脑（做梦）同走这个外壳，
/// 认法是它的工具服务带 `--dream`（Pi 在环境变量 CUEPAD_CUE_MCP 里，Claude Code 在 --mcp-config 的参数里），输出另存到 `usage/dream`。
struct EvalBrain {
    let runtime: AgentKind
    let model: String
    let effort: ThinkingLevel

    static let current: EvalBrain = {
        let runtime: AgentKind = switch evalEnvironment["CUEPAD_CUE_EVAL_RUNTIME"] {
        case "pi": .pi
        case "codex": .codex
        default: .claudeCode
        }
        let model = switch runtime {
        case .pi: "anthropic/claude-sonnet-5-5"
        case .codex: "gpt-6.1-sol"
        default: "opus"
        }
        return EvalBrain(
            runtime: runtime, model: evalEnvironment["CUEPAD_CUE_EVAL_MODEL"] ?? model,
            effort: evalEnvironment["CUEPAD_CUE_EVAL_EFFORT"].flatMap(ThinkingLevel.init(rawValue:)) ?? .medium)
    }()

    var label: String { "\(runtime.name) · \(model) · \(effort.rawValue)" }

    private static let codexAuth = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex/auth.json")

    private static let piModels = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".pi/agent/models.json")

    func launch(in root: URL, agents: [MacAgent] = []) async throws -> CuePad.CueLaunch {
        let home = root.appending(path: "home"), usage = BrainUsage.directory(in: root)
        for directory in [home, usage] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let script = root.appending(path: "brain")
        let executable: URL, login: String
        switch runtime {
        case .pi:
            executable = realPi
            let agent = root.appending(path: "pi-agent")
            try FileManager.default.createDirectory(at: agent, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: Self.piModels, to: agent.appending(path: "models.json"))
            var apiKey = ""
            if model.hasPrefix("anthropic/") {
                let key = try #require(evalEnvironment["ANTHROPIC_API_KEY"], "Pi 用 anthropic/ 模型要 API 密钥：TEST_RUNNER_ANTHROPIC_API_KEY")
                apiKey = " ANTHROPIC_API_KEY='\(key)'"
            }
            login = "export PI_CODING_AGENT_DIR='\(agent.path)'" + apiKey
        case .codex:
            executable = try #require(await ExecutableLocator.system.candidates("codex").first, "需要 codex")
            let config = root.appending(path: "codex-home")
            try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: Self.codexAuth, to: config.appending(path: "auth.json"))
            login = "export CODEX_HOME='\(config.path)'"
        default:
            executable = try #require(await ExecutableLocator.system.candidates("claude").first, "需要 claude")
            let config = root.appending(path: "claude-config")
            try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
            try Data(#"{"hasCompletedOnboarding":true}"#.utf8).write(to: config.appending(path: ".claude.json"))
            _ = try #require(ClaudeLogin.token, "这台 Mac 上的 Claude Code 没登录")
            login = """
                CLAUDE_CODE_OAUTH_TOKEN=$(\(ClaudeLogin.tokenCommand)) || exit 1
                export CLAUDE_CODE_OAUTH_TOKEN CLAUDE_CONFIG_DIR='\(config.path)' DISABLE_AUTOUPDATER=1
                """
        }
        try #"""
            #!/bin/bash
            for name in $(env | sed -nE 's/^((ANTHROPIC|XDG)_[A-Za-z0-9_]*)=.*/\1/p'); do unset "$name"; done
            \#(login)
            export HOME='\#(home.path)'
            out='\#(usage.path)'
            [[ ${CUEPAD_CUE_MCP:-} == *--dream* ]] && out='\#(BrainUsage.dreamDirectory(in: root).path)'
            previous=; for arg in "$@"; do [[ $previous == --mcp-config && $arg == *--dream* ]] && out='\#(BrainUsage.dreamDirectory(in: root).path)'; previous=$arg; done
            mkdir -p "$out"
            exec > >(exec tee "$out/$(date +%s)-$$.jsonl")
            exec '\#(executable.path)' "$@"
            """#.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return CuePad.CueLaunch(executable: script, path: executable.deletingLastPathComponent().path + ":/usr/bin:/bin", agents: agents)
    }

    func enable(_ rig: CueHostTests.Rig) async throws {
        let host = TestApp.hostID
        try await rig.services.macAgents.record()
        try await rig.store.updateCueProfile { [runtime, model, effort] profile in
            profile.hostID = host
            profile.enabledAt = .now
            profile.runtime = .known(runtime)
            profile.model = model
            profile.effort = .known(effort)
        }
    }
}
#endif
