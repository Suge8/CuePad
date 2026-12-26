#if os(macOS)
import CueStore
import CueText
import Foundation
import OSLog

/// 没在跑时来的 `result`（大脑的 `/clear`、子代理交回时的空转）不报成一轮。后台任务落定后什么时候算歇下见 `ClaudeHostedTasks`。
/// 上下文用量取模型回答带的 `usage`：为 0 的是 Claude Code 合成的回答（报错等），不算；`result` 的用量是整轮累加的、停在模型回话之前时全是 0，不用。
/// 托管会话的发话与斜杠命令是先停下（`interrupt`）再送进去开新一轮（`HostedTurns.send`）；
/// 不用 `priority: "now"`：前台工具跑着时它不中止，等工具跑完并进这一轮（实测 2.1.299，各权限模式）。
/// 大脑（不挂桥）与其余控制请求一律回错误，免得这一轮卡住。
/// 托管会话的权限模式是 auto（同终端里 Claude Code 的内置默认），所以不另设模式开关：用户的 allow / deny / ask 规则照旧生效。
/// auto 的安全检查在这个会话里不跑（网关不转它，`ClaudeCodeRuntime.autoModeUnchecked`）时，头一回被拒就换成逐条问（`askEachStep`）。
/// 结束、空闲满时限、让出（桥决定）都经 `end` 下桥、收进程（`HostedProcesses`），后两者不算结束。
@MainActor
final class ClaudeHostedSession: SessionLink {
    private static let log = Logger(subsystem: AppIdentity.id, category: "claude")
    private(set) weak var bridge: Bridge?
    private(set) weak var processes: HostedProcesses?
    let brain: BrainSession?
    private(set) var stream: ClaudeStream?
    private(set) var id: Session.ID?
    let turns: HostedTurns
    var tasks = ClaudeHostedTasks()
    /// 挂着的请求，按到达先后一条条问：几个工具一起跑时，Claude Code 同时发来几条
    var pending: [(request: String, ask: AgentAsk)] = [] {
        didSet { showPending() }
    }
    let deliveries = ClaudeDelivery()
    /// 送进去的提醒（`remind`），它报做完了就拿掉
    var reminders: Set<String> = []
    var clearing: [UUID] = []
    let clearWaits: PendingReplies<UUID, Void>
    private var apiError: String?
    private var fallback = AutoFallback.auto
    /// 报过的上下文用量（`TurnEvent.context`）：用量随每条回答来，窗口到这一轮收尾（`result` 的 `modelUsage`）才知道
    private var contextUsed: Int?
    private var contextWindow: Int?
    /// 压缩线：用户的设置、环境变量与模型怎么定的由它自己算好报出（`get_context_usage` 的 `autoCompactThreshold`，关了自动压缩就没有），
    /// 每轮收尾问一次（`summary` 不调模型，就地估）
    private var compactAt: Int?

    let timing: Timing

    init(bridge: Bridge, processes: HostedProcesses, timing: Timing) {
        self.bridge = bridge
        self.processes = processes
        self.timing = timing
        brain = nil
        turns = HostedTurns(timing: timing)
        clearWaits = Self.clearWaits(timing)
        turns.onChange = { [weak self] in self?.publish(at: .now) }
    }

    init(timing: Timing) {
        self.timing = timing
        brain = BrainSession(agent: .claudeCode)
        turns = HostedTurns(timing: timing)
        clearWaits = Self.clearWaits(timing)
    }

    private static func clearWaits(_ timing: Timing) -> PendingReplies<UUID, Void> {
        PendingReplies(timeout: AgentTimeouts.stop, timing: timing, timeoutError: BridgeError.ackTimeout)
    }

    var live: ClaudeStream {
        get throws {
            guard let stream else { throw BridgeError.sessionEnded }
            return stream
        }
    }

    func launch(
        _ executable: URL, _ arguments: [String], directory: URL, environment: [String: String], timing: Timing
    ) async throws -> ChildProcess {
        let stream = try await ClaudeStream(executable: executable, arguments: arguments, directory: directory, environment: environment, timing: timing)
        self.stream = stream
        stream.onMessage = { [weak self] in self?.received($0) }
        stream.onDraft = { [weak self] in self?.emit(.speaking($0)) }
        stream.onClose = { [weak self] in self?.ended() }
        return stream.process
    }

    func connect(
        sessionID: String, cwd: URL, sessionFile: URL, model: ModelKey?, launchToken: String?, known: (name: String?, firstMessage: String?)?
    ) async throws -> Session {
        let stream = try live
        let info = try await stream.request(["subtype": "initialize"])
        let models = ClaudeCode.models(in: info)
        let listed = (info["commands"]?.array ?? []).compactMap { command -> SlashCommand? in
            guard let name = command["name"]?.string else { return nil }
            let hint = command["argumentHint"]?.string.flatMap { $0.isEmpty ? nil : $0 }
            return SlashCommand(
                name: name, summary: command["description"]?.string.map { $0.clipped(ToolDetail.limit) }, source: .known(.builtin), hint: hint)
        }
        let pid = stream.process.pid
        var session = Session(
            id: Session.bridgeID(sessionID: sessionID, pid: pid), sessionID: sessionID, agent: .claudeCode, sessionFile: sessionFile, pid: pid,
            cwd: cwd, state: .settled, stateSince: .now)
        session.launchToken = launchToken
        session.name = known?.name
        session.firstMessage = known?.firstMessage
        session.availableModels = models
        session.model = models.first { $0.key == model }
        session.commands = listed
        id = session.id
        bridge?.attach(session, via: self)
        return session
    }

    func emit(_ event: TurnEvent, at time: Date = .now) {
        guard turns.apply(event, at: time) else { return }
        brain?.emit(event)
        if let id { bridge?.show(event, in: id) }
    }

    private func noteContext(used: Int?, window: Int?) {
        guard let used, used != contextUsed || window != contextWindow else { return }
        contextUsed = used
        contextWindow = window
        emit(.context(used: used, window: window, compactAt: compactAt))
    }

    private func askCompactAt() {
        guard bridge != nil, let stream else { return }
        Task { [weak self] in
            let usage: JSONValue
            do { usage = try await stream.request(["subtype": "get_context_usage", "detail": "summary"]) } catch {
                Self.log.error("Claude Code 没报压缩线：\(String(describing: error), privacy: .public)")
                return
            }
            guard let self else { return }
            let at = usage["isAutoCompactEnabled"]?.bool == true ? usage["autoCompactThreshold"]?.int : nil
            guard at != compactAt else { return }
            compactAt = at
            if let used = contextUsed { emit(.context(used: used, window: contextWindow, compactAt: at)) }
        }
    }

    private func received(_ message: JSONValue) {
        if message["type"]?.string == "command_lifecycle", let command = message["command_uuid"]?.string?.lowercased(), reminders.contains(command) {
            if ["completed", "cancelled"].contains(message["state"]?.string) { reminders.remove(command) }
            return
        }
        deliveries.observe(message)
        let now = Date.now
        let main = message["parent_tool_use_id"] == nil || message["parent_tool_use_id"] == .null
        switch message["type"]?.string {
        case "control_request":
            asked(message)
        case "control_cancel_request":
            pending.removeAll { $0.request == message["request_id"]?.string }
        case "system":
            system(message, at: now)
        case "assistant" where main:
            answered(message)
        case "user" where main:
            for block in message["message"]?["content"]?.array ?? [] where block["type"]?.string == "tool_result" {
                emit(.toolDone(id: block["tool_use_id"]?.string ?? "", result: brainText(block["content"]), failed: block["is_error"]?.bool == true))
            }
        case "result":
            result(message, at: now)
        case "rate_limit_event":
            if let report = ClaudeCode.quota(message, at: now) { bridge?.emit(.quota(report)) }
        case "command_lifecycle" where message["state"]?.string == "started" && fallback.awaits(message["command_uuid"]?.string):
            fallback = .asking
            emit(.turnStarted)
        case "command_lifecycle" where message["state"]?.string == "started":
            emit(.turnStarted)
            if let id = message["command_uuid"]?.string.flatMap(UUID.init(uuidString:)) { emit(.received(id)) }
        default:
            return
        }
        publish(at: now)
    }

    private func asked(_ message: JSONValue) {
        guard let request = message["request_id"]?.string else { return }
        guard bridge != nil, message["request"]?["subtype"]?.string == "can_use_tool" else {
            try? stream?.write(["type": "control_response", "response": ["subtype": "error", "request_id": .string(request), "error": "CuePad does not handle this request"]])
            return
        }
        pending.append((request, AgentAsk.claude(tool: message["request"]?["tool_name"]?.string ?? "?", input: message["request"]?["input"] ?? .object([:])).presented()))
    }

    private func showPending() { turns.facts.questions = pending.map(\.ask.question) }

    private func answered(_ message: JSONValue) {
        if let usage = message["message"]?["usage"] {
            let used = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"].compactMap { usage[$0]?.int }.reduce(0, +)
            if used > 0 { noteContext(used: used, window: contextWindow) }
        }
        // 这一轮出错时 Claude Code 合成一条带错误类型的回答（`is_api_error_message`），原话就是对话里的那条
        if message["is_api_error_message"]?.bool == true, let code = message["error"]?.string {
            apiError = ClaudeCode.failure(
                code: code, status: message["api_error_status"]?.int,
                message: (message["message"]?["content"]?.array ?? []).compactMap { $0["text"]?.string }.joined(separator: "\n"))
        }
        for block in message["message"]?["content"]?.array ?? [] {
            switch block["type"]?.string {
            case "tool_use":
                emit(.tool(id: block["id"]?.string ?? "", name: block["name"]?.string ?? "?", arguments: String(decoding: (block["input"] ?? [:]).data, as: UTF8.self)))
            case "thinking": turns.facts.work(.thinking)
            default: break
            }
        }
    }

    private func result(_ message: JSONValue, at now: Date) {
        // 一轮在跑时的 `result` 是那一轮的；`/clear` 的回应在歇着时来，为通知跑的那一轮歇着时也可能来
        if !tasks.answered(message), !turns.running { endClear(.success(())) }
        var window = contextWindow
        for usage in (message["modelUsage"]?.object ?? [:]).values {
            if let reported = usage["contextWindow"]?.int { window = reported }
        }
        noteContext(used: contextUsed, window: window)
        askCompactAt()
        // 停下的是不是这一轮以它报的为准：停止发出时它可能刚好换了一轮，`stopping` 记到的是读到的头一个收尾
        let stopped = turns.stopping || message["terminal_reason"]?.string?.hasPrefix("aborted") == true
        if stopped {
            tasks.stopped()
            turns.facts.inFlight = tasks.inFlight
            // 被停下的一轮不一定标出错（那时 `ClaudeStream` 才清掉正在说的话）
            emit(.speaking(nil))
        }
        let failure = stopped ? nil : failure(of: message)
        if let failure {
            deliveries.failed(failure, in: message)
            emit(.failed(failure))
        }
        emit(.turnFinished)
        // 后台子代理等着的批准不随主会话这一轮收掉；这一轮自己的，Claude Code 停下时已收回（`control_cancel_request`）
        showPending()
        apiError = nil
        if case .retrying(let uuid, let since, _) = fallback { fallback = .retrying(uuid: uuid, since: since, held: true) }
        if let owed = tasks.owedSince ?? fallback.since { emit(.turnStarted, at: owed) }
    }

    private func failure(of result: JSONValue) -> String? {
        guard result["is_error"]?.bool == true || apiError != nil else { return nil }
        let errors = (result["errors"]?.array?.compactMap(\.string) ?? []).joined(separator: "\n")
        return [apiError, result["result"]?.string, errors].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
            ?? result["subtype"]?.string ?? String(localized: "未知错误")
    }

    private static func option(_ model: String, current: ModelOption?, in catalog: [ModelOption]) -> ModelOption {
        let named = ClaudeCode.model(model)
        return (current.map { [$0] } ?? []).option(named.key) ?? catalog.option(named.key) ?? named
    }

    private func system(_ message: JSONValue, at now: Date) {
        switch message["subtype"]?.string {
        case "init":
            if let model = message["model"]?.string, let id {
                bridge?.update(id) { session in session.model = Self.option(model, current: session.model, in: session.availableModels) }
            }
        case "background_tasks_changed":
            tasks.list(message["tasks"]?.array ?? [])
            turns.facts.inFlight = tasks.inFlight
        case "status":
            if ClaudeStream.requestsModel(message) { emit(.turnStarted) }
            turns.facts.compacting = message["status"]?.string == "compacting"
        case "permission_denied" where message["decision_reason_code"]?.string == ClaudeCodeRuntime.autoModeUnchecked:
            askEachStep(at: now)
        case "session_title_changed":
            if let title = message["title"]?.string, let id { bridge?.update(id) { $0.name = title } }
        case "task_started":
            // 后台跑的命令（`local_bash`）也报成任务，不是子代理
            guard let task = message["task_id"]?.string, message["task_type"]?.string == "local_agent" else { return }
            working()
            turns.facts.runSubagent(task, name: message["description"]?.string ?? "", role: message["subagent_type"]?.string ?? "", at: now)
        case "task_updated":
            if let task = message["task_id"]?.string, let end = message["patch"]?["end_time"]?.number { tasks.ended(task, at: end) }
        case "task_progress":
            if let task = message["task_id"]?.string, let action = message["description"]?.string {
                turns.facts.updateSubagent(task, at: now) { $0.action = action.clipped(ToolDetail.limit) }
            }
        case "task_notification":
            guard let task = message["task_id"]?.string else { return }
            let phase: SubagentPhase = switch message["status"]?.string {
            case "completed": .done
            case "failed": .failed
            default: .interrupted
            }
            turns.facts.settleSubagent(task, phase, summary: message["summary"]?.string, at: now)
            if let start = tasks.settled(task, run: message["run_id"]?.string, completed: phase == .done, at: now) { emit(.turnStarted, at: start) }
            turns.facts.inFlight = tasks.inFlight
        default:
            break
        }
    }

    /// auto 的安全检查在这个会话里不跑，要检查的每一步都被拒、会话卡住：换成逐条问，要批准的每一步照常经 CuePad 问用户（`asked`）；
    /// 再补一句不显示的话（`isSynthetic`），让模型重做被拒的那一步（拒绝的原话叫它别再试）。大脑不挂桥、答不了权限请求，换了也是拒，不换。
    private func askEachStep(at now: Date) {
        guard bridge != nil, case .auto = fallback, let stream else { return }
        let uuid = UUID().uuidString
        fallback = .retrying(uuid: uuid, since: now, held: false)
        Task { [weak self] in
            do {
                _ = try await stream.request(["subtype": "set_permission_mode", "mode": .string(ClaudeCodeRuntime.askingMode)])
                try stream.write(Self.userMessage(.string(Self.retryRefused), extra: [
                    "session_id": "", "uuid": .string(uuid), "priority": "next", "isSynthetic": true,
                ]))
            } catch {
                self?.retryFailed()
            }
        }
    }

    /// 换模式或补话没送进去：回到 auto，下回被拒再试。补的话没进去就不会有它的 `command_lifecycle`，所以这时一定还在 `retrying`；
    /// 被拒那一轮的 `result` 已到（`held`）时会话是为补的话撑着的，在这里收尾，没到时由它照常收尾。
    private func retryFailed() {
        guard case .retrying(_, _, let held) = fallback else { return }
        fallback = .auto
        if held { emit(.turnFinished) }
        publish(at: .now)
    }

    static let retryRefused = """
        The permission mode is now default instead of auto: each action that needs approval is asked of the user instead of being refused. \
        Retry the step that was refused.
        """

    /// 从 auto 换成逐条问走到哪了，一个进程只换一次。`retrying`：补的那句"重做被拒的那一步"还没被接走。
    /// 它是 `priority: next`，可能在被拒那一轮的 `result` 之前就被并进这一轮（接走即 `asking`，`result` 照常收尾），
    /// 也可能排在 `result` 之后：那时 `held`，会话不歇下，等它接着跑（同 `tasks.owedSince`）。
    private enum AutoFallback {
        case auto
        case retrying(uuid: String, since: Date, held: Bool)
        case asking

        var since: Date? { if case .retrying(_, let since, _) = self { since } else { nil } }
        func awaits(_ command: String?) -> Bool { if case .retrying(let uuid, _, _) = self { command == uuid } else { false } }
    }

    /// 模型真的干起活了：主会话开始回话，或斜杠命令派给了子代理（`context: fork`，它做完才报 completed）。交出去的那句从这里起算收下、
    /// 算它开了这一轮。只请求过模型不算：没登录、额度用完时也报 requesting，随后拒收（2.1.332 实测）。
    func working() {
        turns.asked()
        deliveries.replying()
    }

    func publish(at now: Date) {
        guard let id else { return }
        bridge?.update(id) { turns.facts.publish(to: &$0, at: now) }
    }

    private func ended() {
        deliveries.close()
        turns.closed()
        closeClears()
        if let id { bridge?.detach(id, reason: .closed(reason: "quit")) }
        if let brain, let process = stream?.process {
            Task { brain.exited(await process.exited()) }
        }
    }
}
#endif
