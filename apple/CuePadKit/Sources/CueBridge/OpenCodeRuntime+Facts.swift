#if os(macOS)
import CueStore
import Foundation

extension OpenCodeRuntime {
    /// 只认 v2（v1 的服务接口不同，不做兼容；Homebrew 与官方脚本装的是 v2，npm 上 v2 是 `@opencode/cli`，旧包 `opencode-ai` 仍是 1.x），太旧也是重跑 v2 的安装命令替换它。
    /// 旧技能目录还认单数的 `skill`。
    nonisolated public static let facts = AgentFacts(
        command: "opencode", homeVariable: "OPENCODE_CONFIG_DIR",
        home: home, minimumVersion: AgentVersion(2, 0, 0), installScript: "curl -fsSL https://opencode.ai/v2/install | bash",
        installDirectory: ".opencode/bin", login: .terminal(["auth", "login"]), probe: ask,
        brain: { OpenCodeBrain() },
        skillFolders: ["skills", "skill"], projectFolder: ".opencode", resume: { id, _ in ["--session", id] }, compactsAt: compactsAt)

    /// 窗口减预留：缺省一成五，窗口不小于 32K 时至少 16K（compaction.ts）；`compaction.auto` 关了不压缩。自定的预留不认，照缺省。
    nonisolated private static func compactsAt(_ window: Int, _ paths: AgentPaths) -> Int? {
        let home = home(paths)
        guard !["opencode.json", "opencode.jsonc"].contains(where: { AgentSettings.json(home.appending(path: $0), "compaction", "auto") as? Bool == false }) else { return nil }
        let reserve = window * 15 / 100
        return window - (window >= 32_000 ? max(reserve, 16_000) : reserve)
    }

    nonisolated private static func home(_ paths: AgentPaths) -> URL {
        paths.directory(facts.homeVariable) ?? paths.xdg("XDG_CONFIG_HOME", ".config").appending(path: "opencode", directoryHint: .isDirectory)
    }

    /// 不开 MCP、不读工作目录配置、在临时目录里起服务（`OpenCodeClient.serve`）。免费模型不用登录，所以总有模型；加载完一个都没有（`OpenCodeClient.loadedModels`：
    /// 用户关掉了免费模型、又没连提供方）是没登录，返回 nil。
    nonisolated private static func ask(_ executable: URL, _ probe: AgentProbe) async throws -> MacAgent? {
        let config = jsonString(["policies": [["action": "integration.use", "resource": "mcp:*", "effect": "deny"]]])
        let overrides = probe.paths.launchEnvironment(of: .opencode).merging(["OPENCODE_CONFIG_CONTENT": config, "OPENCODE_DISABLE_PROJECT_CONFIG": "1"]) { $1 }
        let (process, client) = try await OpenCodeClient.serve(
            executable, environment: probe.locator.environment(launching: executable, overrides: overrides),
            directory: FileManager.default.temporaryDirectory)
        return try await withStopped(process, stop: { await $0.stop() }) { _ in
            let models = try await client.loadedModels(timing: probe.timing)
            let model = try await client.defaultModel()
            guard !models.isEmpty else { return nil }
            return MacAgent(kind: .opencode, model: model?.key, models: models.map(\.option), runsFree: try await client.runsFree(on: model))
        }
    }
}
#endif
