#if os(macOS)
import CueAgent
import CueStore
import Foundation

/// 系统提示经 `baseInstructions` 整份替换内置提示（与配置里的 `model_instructions_file` 同一处，参数优先）。
/// 沙箱只读、从不请求批准：Codex 读文件靠 shell，写入被沙箱拒绝。
/// MCP：先读出用户配置里的 MCP 服务（`config/read`），在这个线程上逐个停用，只开 CuePad 的 `cuepad`，它的工具一律放行（`default_tools_approval_mode`）：新版 Codex 的 MCP 工具默认要批准，在“从不请求批准”下就是直接拒掉。
/// `cuepad` 必须连上才算起好（`required`）：不写的话 Codex 开工后只等它一秒左右，机器忙、没赶上的那一轮一个工具都没有，也不报（0.172.0 实测）；到时限还连不上，`thread/start` 报错。
/// 模型看到的输入只有系统提示与环境（工作目录、日期）。Codex 自己的权限说明（`include_permissions_instructions`：“只读沙箱、从不请求批准、不许提权”）关掉：它说的是大脑自己的沙箱，Cue 回答会话的权限确认时会当成会话的规矩、照它拒掉会话写工作区。
/// 用户的 skill 清单（`skills.include_instructions`）、工作目录里的 AGENTS.md（`project_doc_max_bytes` 为 0）、子代理的角色说明与工具（`agents.enabled`；只停用 `multi_agent` 功能不够，模型表声明了 v2 的模型照样开着）、协作模式说明（`include_collaboration_mode_instructions`）也都关掉，见 `overrides`。
/// `<CODEX_HOME>/AGENTS.md` 没有开关（只换配置目录才挡得住，换了会丢登录），用户写了就会进来。
@MainActor
final class CodexBrain: HostedSession {
    /// 停用的功能：会写 Codex 自己的记忆与时间线（memories、chronicle），会跑用户配置的钩子（hooks，也就不会报给 CuePad 成一个会话），
    /// 或会给模型加上读文件以外的能力（apps、plugins、computer_use、browser_use、image_generation）。
    static let disabledFeatures = ["memories", "chronicle", "hooks", "apps", "plugins", "computer_use", "browser_use", "image_generation"]
    static let overrides = [
        "notify=[]", #"web_search="disabled""#, "skills.include_instructions=false", "project_doc_max_bytes=0", "agents.enabled=false",
        "include_collaboration_mode_instructions=false", "include_permissions_instructions=false",
    ]

    /// 只问一句的小会话还停用的：跑命令与看图，读文件也就没有了
    static let handsFeatures = ["shell_tool", "unified_exec", "view_image", "goals", "sleep_tool", "tool_suggest"]

    private let outlet = BrainSession(agent: .codex)
    private let driver = CodexDriver()
    private var threadParams: JSONValue = [:]
    private var models: [CodexModel] = []
    private var model: CodexModel?
    private var level: ThinkingLevel?
    private var fast = false

    var events: AsyncStream<TurnEvent> { outlet.events }
    var seesImages: Bool { model?.seesImages == true }

    func start(_ config: CueBrainConfig) async throws {
        driver.onEvent = { [outlet] event in
            if case .exited(let reason) = event { outlet.exited(reason) } else { outlet.emit(event) }
        }
        do {
            let rpc = try await driver.launch(
                config.executable, arguments: Self.overrides.flatMap { ["-c", $0] } + (Self.disabledFeatures + (config.mcp.isEmpty ? Self.handsFeatures : [])).flatMap { ["--disable", $0] },
                environment: config.launchEnvironment(), directory: config.workingDirectory, timing: config.timing)
            let effective = try await rpc.call("config/read", [:])
            let userServers = effective["config"]?["mcp_servers"]?.object?.keys ?? [:].keys
            var overrides: [String: JSONValue] = Dictionary(uniqueKeysWithValues: userServers.map { ("mcp_servers.\($0).enabled", false) })
            if !config.mcp.isEmpty { overrides["mcp_servers.\(CueMCPServer.name)"] = [
                "command": .string(config.mcp[0]), "args": .array(config.mcp.dropFirst().map(JSONValue.string)),
                "env": .object(config.environment.mapValues(JSONValue.string)), "default_tools_approval_mode": "approve",
                "required": true, "startup_timeout_sec": .number(AgentTimeouts.launch.seconds),
            ] }
            var params: [String: JSONValue] = [
                "cwd": .string(config.workingDirectory.path), "approvalPolicy": "never", "sandbox": "read-only", "ephemeral": true,
                "baseInstructions": .string(config.systemPrompt), "config": .object(overrides),
            ]
            if let model = config.model { params["model"] = .string(model) }
            params["serviceTier"] = config.fast ? "priority" : "default"
            threadParams = .object(params)
            let started = try await driver.open("thread/start", threadParams)
            models = try await CodexModel.list(rpc, hidden: true)
            model = models.first { $0.id == started["model"]?.string }
            fast = config.fast
            guard !fast || model?.supportsFast == true else { throw HostedSessionError.rejected(String(localized: "当前模型不支持加速")) }
            level = config.effort
        } catch {
            await outlet.abandon(stop())
            throw error
        }
    }

    func newSession() async throws {
        guard driver.thread != nil else { throw HostedSessionError.notRunning }
        try await driver.open("thread/start", threadParams)
    }

    func configure(model id: String?, effort: ThinkingLevel?) async throws {
        guard driver.thread != nil else { throw HostedSessionError.notRunning }
        if let id {
            guard let found = models.first(where: { $0.id == id }) else { throw HostedSessionError.rejected(String(localized: "Codex 没有模型 \(id)")) }
            guard !fast || found.supportsFast else { throw HostedSessionError.rejected(String(localized: "当前模型不支持加速")) }
            model = found
        }
        if let effort { level = effort }
    }

    /// 正忙时插进这一轮；这一轮刚好结束就开新的一轮。
    func send(_ text: String, images: [MessageImage], id: UUID) async throws {
        guard driver.thread != nil else { throw HostedSessionError.notRunning }
        let input = CodexRPC.input(text: text, images: images), client = id.uuidString
        if try await driver.steer(input, client: client) { return }
        var options: [String: JSONValue] = ["clientUserMessageId": .string(client)]
        if let model {
            options["model"] = .string(model.id)
            if let level { options["effort"] = .string(CodexModel.effort(level.clamped(to: model.efforts))) }
        }
        try await driver.startTurn(input, options: options)
    }

    func stop() -> @concurrent @Sendable () async -> Void { driver.stop() }
}
#endif
