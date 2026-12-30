#if os(macOS)
import CueAgent
import CueStore
import Foundation

/// 不复用用户的后台服务（`OpenCodeClient.serve`，生命随标准输入）。接口、事件流与一轮的解读都与接入同一份（`OpenCodeClient`、`OpenCodeEvent`、`OpenCodeTurn`，翻出的原样发出）。配置只经环境变量与内联配置，不改用户的文件：
/// - 内联配置（`OPENCODE_CONFIG_CONTENT`，见 `inlineConfig`）定义智能体 `cue`：`system` 整份替换系统提示；权限先全部拒绝，再放行读文件
///   （`read`，连同工作目录外的路径；Cue 只读文件核对证据，搜代码交给会话）与 CuePad 的 MCP 工具；MCP 只开 CuePad 的 `cuepad`（策略拒绝 `mcp:*`、只放 `mcp:cuepad`，
///   用户配置里的 MCP 服务不起），不走 codemode（工具直接给模型）；不留快照；
/// - 不读工作目录的项目配置（`OPENCODE_DISABLE_PROJECT_CONFIG`）。用户全局的 AGENTS.md（OpenCode 配置目录里的）没有开关（只换配置目录
///   才挡得住，换了会丢用户配的提供方），写了就会进来——同 Codex 大脑对 `<CODEX_HOME>/AGENTS.md` 的取舍；
/// - 会话落在用户真实的库里（订阅登录、提供方凭据都在那里）：开会话时带标题（省掉起标题的那次模型调用），metadata 里标上 `cuepadBrain`（值是这台服务的 pid）；接入不托管它们，所以碰不到；
/// - MCP 是起服务后异步连上的：起大脑时等 `/api/mcp` 报 `cuepad` 已连上（`mcp.status.changed` 时再看）、再等它的工具进了工具表
///   （没有信号可等，见 `mcpToolsSettle`），之前说的话模型看不到它的工具；
/// - 换模型与强度先在 `/api/model` 里认：服务对不存在的模型也回 204。
@MainActor
final class OpenCodeBrain: HostedSession {
    private let session = BrainSession(agent: .opencode)
    var events: AsyncStream<TurnEvent> { session.events }
    private var process: ChildProcess?
    private var client: OpenCodeClient?
    private var directory = ""
    private var create: Create?
    private var sessionID: String?
    private var models: [OpenCodeModel] = []
    private var model: OpenCodeModel?
    private var level: ThinkingLevel?
    var seesImages: Bool { model?.seesImages == true }
    private var turn = OpenCodeTurn()
    private let mcpChanges = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))

    nonisolated static let agent = "cue"
    /// MCP 连上后等它的工具进工具表的时长。OpenCode 没有可观察的信号（实测 2.1.4）：服务自己的 /openapi.json（124 个接口，含
    /// /api/experimental/ 下的）没有列工具表的接口，v1 的 experimental/tool/ids 已不在（非 /api 的路径落到网页界面）；工具表重载完也不发事件。
    /// 依据是二进制里的 `@opencode/McpTool` 服务：订阅 `mcp.tools.changed`（连上时先于 `connected` 状态发出），`debounce("100 millis")`
    /// 之后才 `tools()` 并 `reload()` 工具注册表；一轮开始时取的是那一刻的工具表。这里取防抖的三倍。
    /// 失效时（OpenCode 拉长防抖或改了重载）：紧接着起大脑说的第一句，那一步的请求里没有 CuePad 的工具，模型调了会得到
    /// "No tool named … is currently available"，下一步才有；`RealBrainTests` 的并进一轮用例（第一句就调 echo）会因此失败。
    private static let mcpToolsSettle: Duration = .milliseconds(300)

    private struct Create: Encodable {
        var agent = OpenCodeBrain.agent
        var title = "Cue"
        var metadata: OpenCodeSessionInfo.Metadata
        var location: OpenCodeLocation
        var model: OpenCodeModelRef
    }

    func start(_ config: CueBrainConfig) async throws {
        do {
            directory = config.workingDirectory.path
            let environment = config.launchEnvironment(adding: [
                "OPENCODE_CONFIG_CONTENT": jsonString(Self.inlineConfig(config)), "OPENCODE_DISABLE_PROJECT_CONFIG": "1",
            ])
            let (process, client) = try await OpenCodeClient.serve(
                config.executable, environment: environment, directory: config.workingDirectory, timing: config.timing)
            self.process = process
            self.client = client
            Task { [weak self] in
                let reason = await process.exited()
                self?.session.exited(reason)
            }
            try await follow(client)
            try await sweep(client)
            if !config.mcp.isEmpty {
                try await withDeadline(AgentTimeouts.launch, orThrow: HostedSessionError.rejected(String(localized: "CuePad 的工具连接超时"))) {
                    try await self.mcpReady(client)
                }
            }
            models = try await client.loadedModels(directory: directory, timing: config.timing)
            // 模型表没读到（`loadedModels` 到时给空表）不算它不认这个模型
            if config.model != nil, models.isEmpty { throw HostedSessionError.rejected(String(localized: "OpenCode 模型列表读取失败")) }
            let model: OpenCodeModel?
            if let ref = config.model {
                do { model = try find(ref) } catch HostedSessionError.rejected(let message) { throw HostedSessionError.modelUnusable(message) }
            } else {
                model = try await client.defaultModel(directory: directory)
            }
            guard let model else { throw HostedSessionError.rejected(String(localized: "OpenCode 没有可用的模型")) }
            self.model = model
            level = config.effort
            let create = Create(
                metadata: .init(cuepadBrain: process.pid), location: OpenCodeLocation(directory: directory),
                model: model.ref(level.flatMap(model.variant)))
            self.create = create
            sessionID = try await open(create, on: client)
        } catch {
            await session.abandon(stop())
            throw error
        }
    }

    private static func inlineConfig(_ config: CueBrainConfig) -> [String: Any] {
        let allowed = config.mcp.isEmpty ? [] : ["read", "external_directory", "\(CueMCPServer.toolPrefix(on: .opencode))*"]
        let permissions = [["action": "*", "resource": "*", "effect": "deny"]] + allowed.map { ["action": $0, "resource": "*", "effect": "allow"] }
        return [
            "default_agent": agent, "snapshots": false,
            "agents": [agent: ["mode": "primary", "description": "Cue", "system": config.systemPrompt, "permissions": permissions]],
            "policies": [
                ["action": "integration.use", "resource": "mcp:*", "effect": "deny"],
                ["action": "integration.use", "resource": "mcp:\(CueMCPServer.name)", "effect": "allow"],
            ],
            "mcp": ["servers": config.mcp.isEmpty ? [:] : [CueMCPServer.name: ["type": "local", "command": config.mcp, "codemode": false, "environment": config.environment]]],
        ]
    }

    private func follow(_ client: OpenCodeClient) async throws {
        let stream = client.events()
        // 用流而不是 continuation 等第一声连上：调用方被取消时 `next()` 当场返回 nil
        let (connected, announce) = AsyncThrowingStream.makeStream(of: Void.self)
        Task { [weak self] in
            var announced = false
            do {
                for try await event in stream {
                    if event.type == "server.connected" {
                        announced = true
                        announce.yield()
                    } else {
                        self?.received(event)
                    }
                }
                announce.finish(throwing: announced ? nil : HostedSessionError.notRunning)
            } catch {
                announce.finish(throwing: announced ? nil : error)
            }
            if let self, self.client != nil { self.process?.end() }
        }
        var first = connected.makeAsyncIterator()
        guard try await first.next() != nil else { throw CancellationError() }
    }

    private func sweep(_ client: OpenCodeClient) async throws {
        for info in try await client.sessions("&directory=" + OpenCodeClient.escaped(directory)) {
            guard let pid = info.metadata?.cuepadBrain, SessionProcess.running(pid: pid) == nil else { continue }
            try await client.call("DELETE", "/api/session/\(info.id)")
        }
    }

    private func mcpReady(_ client: OpenCodeClient) async throws {
        var changes = mcpChanges.stream.makeAsyncIterator()
        while true {
            let servers = try await client.get(OpenCodeData<[OpenCodeMCPServer]>.self, "/api/mcp", directory: directory).data
            let status = servers.first { $0.name == CueMCPServer.name }?.status
            switch status?.status {
            case "connected":
                try await Task.sleep(for: Self.mcpToolsSettle)
                return
            case nil, "pending": guard await changes.next() != nil else { throw HostedSessionError.notRunning }
            default: throw HostedSessionError.rejected(String(localized: "无法连接 CuePad 的工具：\(status?.error ?? status?.status ?? "")"))
            }
        }
    }

    private func find(_ ref: String) throws -> OpenCodeModel {
        guard let key = AgentKind.opencode.modelKey(ref), let found = models.first(where: { $0.key == key }) else {
            throw HostedSessionError.rejected(String(localized: "OpenCode 没有模型 \(ref)"))
        }
        return found
    }

    private func open(_ create: Create, on client: OpenCodeClient) async throws -> String {
        let data = try await client.call("POST", "/api/session", directory: directory, body: create)
        return try JSONDecoder().decode(OpenCodeData<OpenCodeSessionInfo>.self, from: data).data.id
    }

    func newSession() async throws {
        guard let client, var create, let old = sessionID, let model else { throw HostedSessionError.notRunning }
        create.model = model.ref(level.flatMap(model.variant))
        sessionID = try await open(create, on: client)
        turn = OpenCodeTurn()
        try await client.call("DELETE", "/api/session/\(old)")
    }

    func configure(model ref: String?, effort: ThinkingLevel?) async throws {
        guard let client, let sessionID, let current = model else { throw HostedSessionError.notRunning }
        let target = try ref.map(find) ?? current
        let level = effort ?? level
        struct Switch: Encodable { var model: OpenCodeModelRef }
        try await client.call(
            "POST", "/api/session/\(sessionID)/model", directory: directory, body: Switch(model: target.ref(level.flatMap(target.variant))))
        model = target
        self.level = level
    }

    func send(_ text: String, images: [MessageImage], id: UUID) async throws {
        guard let client, let sessionID else { throw HostedSessionError.notRunning }
        struct File: Encodable { var uri: String }
        struct Metadata: Encodable { var cuepadDelivery: String }
        struct Prompt: Encodable { var text: String; var files: [File]; var metadata: Metadata; var delivery = "steer" }
        let files = images.map { File(uri: $0.dataURL) }
        let prompt = Prompt(text: text, files: files, metadata: Metadata(cuepadDelivery: id.uuidString))
        try await client.call("POST", "/api/session/\(sessionID)/prompt", directory: directory, body: prompt)
    }

    func stop() -> @concurrent @Sendable () async -> Void {
        let process = process, client = client, sessionID = sessionID
        self.client = nil
        self.sessionID = nil
        mcpChanges.continuation.finish()
        return {
            if let client, let sessionID {
                _ = try? await withDeadline(AgentTimeouts.end, orThrow: CancellationError()) {
                    try await client.call("DELETE", "/api/session/\(sessionID)")
                }
            }
            await process?.stop()
        }
    }

    private func received(_ event: OpenCodeEvent) {
        if event.type == "mcp.status.changed" { mcpChanges.continuation.yield() }
        guard let sessionID, event.data.sessionID == sessionID else { return }
        for event in turn.apply(event, models: models) { session.emit(event) }
    }
}
#endif
