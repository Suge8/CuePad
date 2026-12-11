#if os(macOS)
import CueStore
import Foundation

extension AgyRuntime {
    /// 官方脚本装进 `~/.local/bin/agy`（Homebrew 的 cask 装进 PATH 上的目录，检测都查），平时自己在后台升级，也有 `agy update`。
    /// 版本照常问 `--version`（1.5.22 实测 0.05 秒，不起服务）；要的是验过 ACP 用法（追加系统提示、`session/list`）的最旧一版。
    /// 它的目录是 `$HOME/.gemini`（没有自己的环境变量，换位置只能换 HOME；凭证在系统钥匙串与这个目录里）：CuePad 起它不改它的环境，
    /// 也不替它整理技能与全局规则（`sharesLibrary`：它读哪几份没核实，那个目录里还有凭证）。
    /// 登录经 ACP 的 `authenticate`（Google 账号那一种）：它自己开浏览器，登完才回（`agy acp --login` 要在终端里贴验证码）。
    nonisolated public static let facts = AgentFacts(
        command: "agy", homeVariable: "HOME", home: { $0.user(".gemini") }, minimumVersion: AgentVersion(1, 5, 22),
        installScript: "curl -fsSL https://antigravity.google/cli/install.sh | bash", upgradeCommand: "agy update", login: .acp(arguments: AgyDialect.arguments, method: "oauth-personal"),
        homeMeansInstalled: false, releasesIdleHosted: true, probe: ask, brain: { ACPSession(dialect: AgyDialect()) }, sharesLibrary: false,
        projectFolder: ".gemini", resume: { id, _ in ["--conversation", id] })

    /// 只握手、列会话（不开会话：开了就落一个空会话进它的历史）。没登录时列会话回 ACP 的 `auth_required`。
    /// 模型与思考档不在握手里，会话开起来才报（配置项），这里不报。
    nonisolated private static func ask(_ executable: URL, _ probe: AgentProbe) async throws -> MacAgent? {
        let environment = probe.locator.environment(launching: executable, overrides: probe.paths.launchEnvironment(of: .agy))
        let connection = try await ACPConnection.launch(executable, AgyDialect.arguments, environment: environment)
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
