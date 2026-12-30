#if os(macOS)
import CueStore
import Foundation

extension AgyRuntime {
    /// 官方脚本装进 `~/.local/bin/agy`（Homebrew 的 cask 装进 PATH 上的目录，检测都查），平时自己在后台升级，也有 `agy update`。
    /// 版本照常问 `--version`（1.5.22 实测 0.05 秒，不起服务）；要的是验过 ACP 用法（追加系统提示、`session/list`）的最旧一版。
    /// 它的目录是 `$HOME/.gemini`（会话、设置、日志），没有自己的环境变量。换位置用它的 `--gemini_dir`：要放在子命令前面，`acp`、`usage` 与终端界面才都认，
    /// 帮助里只在 `agy acp` 下列了（1.5.22、1.5.27、1.6.1 实测）。`CUEPAD_GEMINI_DIR` 是 CuePad 自己的变量，隔离运行时给，平时没有、起它什么都不多带。
    /// 登录在系统钥匙串里，不随目录换：隔离运行用的是这台 Mac 上登着的号。不换 HOME：换了它读不到钥匙串里的登录，它起的 git、gh、shell 也读不到真实的配置。
    /// CuePad 不替它整理技能与全局规则（`sharesLibrary`：它读哪几份没核实）。
    /// 登录经 ACP 的 `authenticate`（Google 账号那一种）：它自己开浏览器，登完才回（`agy acp --login` 要在终端里贴验证码）。
    nonisolated public static let facts = AgentFacts(
        command: "agy", homeVariable: "CUEPAD_GEMINI_DIR", minimumVersion: AgentVersion(1, 5, 22),
        installScript: "curl -fsSL https://antigravity.google/cli/install.sh | bash", upgradeCommand: "agy update", login: .acp(arguments: AgyDialect.arguments, method: "oauth-personal"),
        homeOption: "--gemini_dir", homeMeansInstalled: false, releasesIdleHosted: true, probe: ask, brain: { ACPSession(dialect: AgyDialect()) }, smallModel: "flash", sharesLibrary: false,
        projectFolder: ".gemini", resume: { id, _ in ["--conversation", id] })

    /// 只握手、列会话（不开会话：开了就落一个空会话进它的历史）。没登录时列会话回 ACP 的 `auth_required`。
    /// 模型与思考档不在握手里，会话开起来才报（配置项），这里不报。
    nonisolated private static func ask(_ executable: URL, _ probe: AgentProbe) async throws -> MacAgent? {
        let environment = probe.locator.environment(launching: executable, overrides: probe.paths.launchEnvironment(of: .agy))
        let connection = try await ACPConnection.launch(executable, probe.paths.launchArguments(of: .agy, AgyDialect.arguments), environment: environment)
        return try await withStopped(connection, stop: { await $0.shutdown() }) { connection in
            do {
                try await connection.call("session/list", [:])
            } catch ACPError.server(ACPError.authRequired, _) {
                return nil
            }
            return MacAgent(kind: .agy, model: nil, models: [])
        }
    }
}
#endif
