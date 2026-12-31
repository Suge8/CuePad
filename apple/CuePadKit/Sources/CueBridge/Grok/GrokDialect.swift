#if os(macOS)
import CueAgent
import CueStore
import Foundation

/// Grok Build 与 ACP 标准不同的地方（`ACPDialect`）。起的是 `grok agent --no-leader stdio`：不连 leader（Grok 常驻的会话进程；连上了
/// CuePad 起的进程只是它的客户端，会话活在 leader 里、退出也不走）。扩展方法与通知都在 `_x.ai/` 下（源码 xai-grok-shell 的 extensions/）：
/// - 一轮：Agent 自己开的一轮从 `_x.ai/queue/changed` 带上 `runningPromptId` 起，每一轮都以 `_x.ai/session_notification` 的
///   `turn_completed` 结束（出错的原话在 `agent_result`）；
/// - 上下文：每次请求模型的 `response_completed` 的用量，输入是未缓存、缓存读、缓存写三项之和；窗口是会话的模型清单里这个模型的 `totalContextTokens`；
/// - 正忙时插话：`_x.ai/interject`（只收文字），下一次请求模型时并进这一轮；最后一次请求在飞时插进的，这一轮接着再请求一次收下它。
///   这一轮已经不再请求模型（如停止钩子在跑）时插话搁浅，收尾后它以搁浅的原话自己开一轮（`runningPromptId` 是 `interject-fallback-…`，
///   `runningText` 是原话，先于这一轮 `session/prompt` 的回应到；1.0.70 实测）。收下插话的那一刻不报（`_x.ai/session/interjection` 在受理时就发），
///   所以只按搁浅认（`ACPSteer` 不带标识）。插话在会话记录里也不带标识，Cue 说的一句认不出是谁说的，不这样交；
/// - 斜杠命令也是一轮：/compact、/context 一个字不说就收尾，/session-info、/workflow 印的字带 `_meta.hostTurn`；/goal 先派子代理写计划
///   （`subagent_spawned`）、主会话随后才开口（1.0.92 实测）；
/// - 图：握手不报能收图，实际收（`image_normalize`，太小的丢掉、太大的压缩）；
///
/// 当大脑（`brain`）：
/// - 配置目录（`GROK_HOME`）换成本次运行的临时目录：会话不落进用户的历史，用户的配置、钩子、技能、记忆、MCP 服务都不读；
///   登录照用用户的（用户给了 `GROK_AUTH_PATH` 照用，否则指到用户配置目录里的 `auth.json`；有 `XAI_API_KEY` 也认）。Claude Code、Cursor 的钩子、技能、规则、
///   MCP 与组织下发的 MCP 都关掉（`compat` 各项、`GROK_MANAGED_MCPS_ENABLED`），工作流清单、每轮摘要、标题刷新、自动更新也关掉；
/// - 系统提示经会话的智能体定义（`_meta.agentProfile`）整份替换（`promptMode: full`）：换模型时也不丢（`systemPromptOverride` 换模型就被清空，
///   源码 model_switch.rs）。系统提示会被当成 MiniJinja 模板渲染（`${{ }}`、`${% %}`），整份包在 raw 块里原样交；
/// - 工具只有读文件的三样（`read_file`、`grep`、`list_dir`）与 Grok 调 MCP 工具的那两样，关掉默认注入；不读 AGENTS.md、不找技能。
///   Grok 不把 MCP 工具放进模型的工具清单（源码 sampler_turn.rs 的 `tool_definitions_builtins_only`），模型经 `search_tool` 按关键词
///   找到 CuePad 的工具与参数、经 `use_tool` 调它；只能调清单里的工具，照名字直接调的真模型不会发（实测 grok-4.7-build-fast 改去 grep 文件），
///   所以这两样不能关（工具白名单下它们也总在，tool_list.rs）。
/// - 第一条输入只有工作目录与日期（`userMessageTemplate`），没有 Grok 默认的规则、技能、MCP 清单；
/// - 不问权限（`_meta.yoloMode`）：带着智能体定义的会话默认是自动审查，审查本身要请求一次模型、还会拦下 CuePad 的工具；
///   能用的只有读文件与 CuePad 的工具，用不着审查。万一仍来问，驱动一律允许（`ACPSession`）。
struct GrokDialect: ACPDialect {
    var agent: AgentKind { .grok }
    var arguments: [String] { Self.arguments }
    static let arguments = ["agent", "--no-leader", "stdio"]
    var account: ModelAccount? { AgentKind.grok.quotaAccount }
    var connectsMCPLater: Bool { true }
    /// 排着的 `session/prompt` 还没跑起来时插话，它先以插话补开一轮、再跑那一句（1.0.70 实测）
    var queuesPrompts: Bool { true }

    /// 只问一句的小会话：清单空着时它退回全套（连跑命令的都有，1.0.122 实测），所以留一个什么都碰不到的
    static let idleTools = ["todo_write"]
    static let readingTools = ["read_file", "grep", "list_dir"]
    static let brainSwitches: [String: String] = Dictionary(uniqueKeysWithValues:
        ["CLAUDE", "CURSOR"].flatMap { vendor in ["HOOKS", "MCPS", "SKILLS", "RULES", "AGENTS"].map { ("GROK_\(vendor)_\($0)_ENABLED", "false") } }
        + [("GROK_MANAGED_MCPS_ENABLED", "false"), ("GROK_WORKFLOWS", "0"), ("GROK_TURN_SUMMARY", "0"), ("GROK_TITLE_REFRESH", "0"),
           ("GROK_DISABLE_AUTOUPDATER", "1")])
    static let firstMessage = """
        <user_info>
        Workspace Path: ${{ workspace_path }}
        ${% if today_local %}Today's date: ${{ today_local }}
        ${% endif %}</user_info>
        """

    func brain(_ config: CueBrainConfig, directory: URL) throws -> ACPBrainSetup {
        let home = directory.appending(path: "grok", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        func variable(_ name: String) -> String? {
            (config.environment[name] ?? ProcessInfo.processInfo.environment[name]).flatMap { $0.isEmpty ? nil : UserHome.expanding($0) }
        }
        // 用户自己指定的凭据文件照用；没指定时是用户配置目录里的那份（配置目录换成了临时目录，不指过去就找不到）
        let auth = variable("GROK_AUTH_PATH")
            ?? (variable(GrokRuntime.facts.homeVariable).map { URL(filePath: $0, directoryHint: .isDirectory) }
                ?? UserHome.directory.appending(path: ".grok", directoryHint: .isDirectory)).appending(path: "auth.json").path
        let profile: JSONValue = [
            "name": "cue", "description": "Cue", "promptMode": "full", "promptBody": .string("${% raw %}\(config.systemPrompt)${% endraw %}"),
            "tools": .array((config.mcp.isEmpty ? Self.idleTools : Self.readingTools).map(JSONValue.string)), "injectDefaultTools": false,
            "agentsMd": false, "discoverSkills": false, "userMessageTemplate": ["custom": .string(Self.firstMessage)],
        ]
        return ACPBrainSetup(
            environment: Self.brainSwitches.merging([GrokRuntime.facts.homeVariable: home.path, "GROK_AUTH_PATH": auth]) { $1 },
            meta: ["agentProfile": profile, "yoloMode": .bool(!config.mcp.isEmpty)])
    }

    @MainActor func steer(
        _ text: String, images: [MessageImage], deliveryID: String?, session: String, on connection: ACPConnection
    ) async throws -> ACPSteer? {
        guard images.isEmpty, deliveryID == nil else { return nil }
        try await connection.call("_x.ai/interject", ["sessionId": .string(session), "text": .string(text)])
        return ACPSteer()
    }

    static let strandedPrefix = "interject-fallback-"

    @MainActor func rename(_ name: String, session: String, cwd: URL, on connection: ACPConnection) async throws -> Bool {
        try await connection.call("_x.ai/session/rename", ["sessionId": .string(session), "title": .string(name), "cwd": .string(cwd.path)])
        return true
    }

    func promptMeta(deliveryID: String?) -> JSONValue? {
        deliveryID.map { ["promptId": .string(GrokHistory.deliveryPrefix + $0)] }
    }

    func signals(_ method: String, _ params: JSONValue) -> [ACPSignal] {
        switch method {
        case "_x.ai/queue/changed":
            guard let running = params["runningPromptId"]?.string else { return [] }
            return running.hasPrefix(Self.strandedPrefix) ? [.stranded(text: params["runningText"]?.string ?? "")] : [.turnStarted] + (GrokHistory.delivery(running).map { [.running($0)] } ?? [])
        case "_x.ai/mcp/server_status" where params["name"]?.string == CueMCPServer.name:
            switch params["status"]?.string {
            case "ready": return [.mcp(failure: nil)]
            case "unavailable", "needsauth": return [.mcp(failure: params["reason"]?.string ?? params["status"]?.string)]
            default: return []
            }
        case "_x.ai/session_notification":
            let update = params["update"]
            switch update?["sessionUpdate"]?.string {
            case "turn_completed":
                // 限流（`rate_limit`）收尾时没有 `agent_result`：原话只在它回应的错误里，Grok 自己开的一轮没有回应，只知道是限流（1.0.122 实测）
                let stop = update?["stop_reason"]?.string, failed = stop == "error" || stop == "rate_limit"
                return [.turnFinished(failure: failed ? update?["agent_result"]?.string ?? stop : nil)]
            case "response_completed":
                let usage = update?["usage"]
                let used = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"].compactMap { usage?[$0]?.int }.reduce(0, +)
                return [.context(used: used)]
            case "subagent_spawned": return [.dispatched]
            default: return []
            }
        default:
            return []
        }
    }

    func prints(_ update: JSONValue) -> Bool { update["_meta"]?["hostTurn"]?.bool == true }

    /// 名字在 `_meta["x.ai/tool"].name`（标准的 `title` 随后会换成给人看的说法）；经 `use_tool` 调的 MCP 工具报成它转调的那一个。
    func tool(_ call: JSONValue) -> (name: String, input: JSONValue) {
        let name = call["_meta"]?["x.ai/tool"]?["name"]?.string ?? call["title"]?.string ?? "?"
        let input = call["rawInput"] ?? [:]
        guard name == Self.useTool, let target = input["tool_name"]?.string else { return (name, input) }
        return (target, input["tool_input"] ?? [:])
    }

    static let useTool = "use_tool"

    /// `_meta["x.ai/tool"].kind` 是 Grok 自己报的类别（1.0.92 实测；标准的 `kind` 到随后的更新里才有，列目录在那里是 `other`）
    private static let steps = ["execute": "bash", "read": "read", "edit": "edit", "search": "grep", "list": "ls"]

    func step(_ call: JSONValue) -> (name: String, input: JSONValue) {
        let (name, input) = tool(call), own = call["_meta"]?["x.ai/tool"]
        let path = input["target_file"] ?? input["target_directory"] ?? input["file_path"] ?? input["path"]
        guard name == own?["name"]?.string, let step = own?["kind"]?.string.flatMap({ Self.steps[$0] }), case .object(var fields) = input,
              path != nil || fields["command"] != nil else { return (name, input) }
        fields["path"] = path
        return (step, .object(fields))
    }

    /// 标准的 `content` 里没有时取 `rawOutput`：MCP 工具的是 `output` 里成败那一项（`OkayOutput`、`ErrorOutput`），命令的是给模型的那段输出。
    func toolResult(_ update: JSONValue) -> String {
        let text = ACPContent.text(update["content"])
        guard text.isEmpty, let raw = update["rawOutput"] else { return text }
        return raw["output_for_prompt"]?.string ?? raw["output"]?.string ?? raw["output"]?.object?.values.compactMap(\.string).first ?? ACPContent.text(raw["output"])
    }

    func window(of model: String, in session: JSONValue) -> Int? {
        session["models"]?["availableModels"]?.array?.first { $0["modelId"]?.string == model }?["_meta"]?["totalContextTokens"]?.int
    }

    func acceptsImages(_ agent: JSONValue) -> Bool { true }
}
#endif
