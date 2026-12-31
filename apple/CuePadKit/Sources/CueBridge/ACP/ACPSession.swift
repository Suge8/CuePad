#if os(macOS)
import CueAgent
import CueStore
import Foundation

/// 各家与标准不同的地方只经 `ACPDialect`。一轮的事件在这里判一次，同一处交给三边——一轮的状态（`HostedTurns`）、大脑的事件流与桥上的草稿、上下文（`emit`）。
/// 各家报 CuePad 开的那一轮结束时只记下出错的原文，等回应再结束：回应之前各家还会报这一轮之后的事（Grok 把搁浅的插话转成它自己开的一轮，
/// 1.0.70 实测先于回应到），要排在这一轮结束之后。回应只结束它自己开的那一轮；被停下（`session/cancel`）照常结束、不算出错；回错误的是出错（各家报的原文，没有就是 `ACPError` 的原话）。
/// 正在说的话：`agent_message_chunk` 逐字累积（ACP 不分条：工具调用前后各是一条）。
/// 载入旧会话（`session/load`）时 Agent 把历史重放成通知：不算，只交给 `onRecord`。
@MainActor
final class ACPSession {
    let dialect: any ACPDialect
    private(set) weak var bridge: Bridge?
    private(set) weak var processes: HostedProcesses?
    let brain: BrainSession?
    private let brief: SessionBrief?
    private(set) var connection: ACPConnection?
    private(set) var sessionID: String?
    private(set) var cwd: URL?
    private(set) var id: Session.ID?
    let turns: HostedTurns
    private(set) var opened: JSONValue = [:]
    var options: [JSONValue] = []
    private var commands: [SlashCommand] = []
    /// 挂着的请求，按到达先后一条条问（协议允许 Agent 同时发几条）
    var pending: [(request: JSONValue, ask: AgentAsk)] = [] {
        didSet { turns.facts.questions = pending.map(\.ask.question) }
    }
    private var turn = 0
    private var prompted: Int?
    private var promptRunning = false
    private var reported: String?
    private var agentTurnNext = false
    var steers = ACPSteers()
    private var draft: DraftParts?
    private let changes = Occurrences(timeout: nil, timeoutError: BridgeError.ackTimeout)
    private var loading = false
    private var mcp: Result<Void, HostedSessionError>?
    private var mcpWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var contextUsed: Int?
    var contextWindow: Int?
    var brainSetup: (config: CueBrainConfig, setup: ACPBrainSetup)?
    var configured: (model: String?, effort: ThinkingLevel?) = (nil, nil)
    var onRecord: ((_ sessionID: String, ACPRecord) -> Void)?

    init(dialect: any ACPDialect, bridge: Bridge, brief: SessionBrief, processes: HostedProcesses, timing: Timing = .system) {
        self.dialect = dialect
        self.bridge = bridge
        self.brief = brief
        self.processes = processes
        brain = nil
        turns = HostedTurns(timing: timing)
        turns.onChange = { [weak self] in self?.publish() }
    }

    init(dialect: any ACPDialect) {
        self.dialect = dialect
        brain = BrainSession(agent: dialect.agent)
        brief = nil
        turns = HostedTurns()
    }

    var live: ACPConnection {
        get throws {
            guard let connection, !connection.isClosed else { throw brain == nil ? BridgeError.sessionEnded : HostedSessionError.notRunning }
            return connection
        }
    }

    var agent: AgentKind { dialect.agent }
    var reporter: (any ACPTurnReporter)? { dialect as? any ACPTurnReporter }
    var seesImages: Bool { connection.map { dialect.acceptsImages($0.agent) } ?? false }

    @discardableResult
    func launch(
        _ executable: URL, environment: [String: String], directory: URL, arguments: [String]? = nil, timing: Timing = .system, spawned: (ChildProcess) async throws -> Void = { _ in }
    ) async throws -> ACPConnection {
        let connection = try await ACPConnection.launch(
            executable, arguments ?? dialect.arguments, environment: environment, directory: directory, timing: timing, spawned: spawned)
        connection.onNotification = { [weak self] in self?.notified($0, $1) }
        connection.onRequest = { [weak self] method, params, request in self?.asked(method, params, request: request) ?? false }
        connection.onClose = { [weak self] in self?.ended() }
        self.connection = connection
        return connection
    }

    @discardableResult
    func open(in directory: URL, mcpServers: [JSONValue] = [], meta: JSONValue? = nil) async throws -> String {
        var params: [String: JSONValue] = ["cwd": .string(directory.path), "mcpServers": .array(mcpServers)]
        if let meta { params["_meta"] = meta }
        mcp = nil
        let result = try await live.call("session/new", .object(params)) { [weak self] result in
            if let id = result["sessionId"]?.string { self?.adopt(id, in: directory, result) }
        }
        guard let id = result["sessionId"]?.string else { throw ACPError.server(code: 0, message: "session/new 没有回会话 id") }
        return id
    }

    func load(_ sessionID: String, in directory: URL) async throws -> String {
        loading = true
        try await live.call("session/load", ["sessionId": .string(sessionID), "cwd": .string(directory.path), "mcpServers": []]) { [weak self] in
            self?.adopt(sessionID, in: directory, $0)
        }
        return sessionID
    }

    private func adopt(_ sessionID: String, in directory: URL, _ result: JSONValue) {
        loading = false
        self.sessionID = sessionID
        cwd = directory
        opened = result
        options = result["configOptions"]?.array ?? []
        contextWindow = currentModel.flatMap { dialect.window(of: $0, in: opened) }
    }

    func attach(_ session: Session) {
        id = session.id
        var session = session
        publishOptions(to: &session)
        session.commands = commands
        bridge?.attach(session, via: self)
    }

    func mcpReady(within limit: Duration) async throws {
        guard dialect.connectsMCPLater else { return }
        if mcp == nil {
            let timer = Task { [weak self] in
                guard (try? await Task.sleep(for: limit)) != nil, let self, self.mcp == nil else { return }
                self.settleMCP(.failure(.rejected(String(localized: "CuePad 的工具连接超时"))))
            }
            defer { timer.cancel() }
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { mcpWaiters[id] = $0 }
            } onCancel: {
                Task { @MainActor [weak self] in self?.mcpWaiters.removeValue(forKey: id)?.resume() }
            }
            try Task.checkCancellation()
        }
        try mcp?.get()
    }

    private func settleMCP(_ outcome: Result<Void, HostedSessionError>) {
        mcp = outcome
        mcpWaiters.values.forEach { $0.resume() }
        mcpWaiters = [:]
    }

    func prompt(_ blocks: [JSONValue], deliveryID: String? = nil) throws {
        let connection = try live
        guard let sessionID else { throw HostedSessionError.notRunning }
        var params: [String: JSONValue] = ["sessionId": .string(sessionID), "prompt": .array(blocks)]
        if let meta = dialect.promptMeta(deliveryID: deliveryID) { params["_meta"] = meta }
        let mine = begin()
        onRecord?(sessionID, .said(blocks, deliveryID: deliveryID))
        prompted = mine
        promptRunning = !dialect.queuesPrompts
        connection.request("session/prompt", .object(params)) { [weak self] reply in
            switch reply {
            case .success: self?.finish(mine, failure: nil)
            case .failure(.server(_, let message)): self?.finish(mine, failure: message)
            case .failure: break
            }
        }
    }

    /// 交出一句：标准的交出即开轮（`prompt`），自己报每一轮的那家开始办了才回
    func say(_ blocks: [JSONValue], deliveryID: String? = nil, by opener: TurnOpener? = nil) async throws {
        guard let reporter else { return try prompt(blocks, deliveryID: deliveryID) }
        guard let sessionID else { throw HostedSessionError.notRunning }
        try await reporter.say(blocks, deliveryID: deliveryID, by: opener, session: sessionID, on: live, answered: turns.hand(opener))
    }

    /// 请 Agent 停下这一轮（`session/cancel`，标准里没有回执）：收尾由 `HostedTurns` 等它的回应。
    /// 没在跑就不发：交出即开轮（`begin`），没有开始晚到的窗口。
    func cancel() throws {
        guard turns.running, let sessionID else { return }
        decline()
        try live.notify("session/cancel", ["sessionId": .string(sessionID)])
    }

    /// 在跑的是 CuePad 开的那一轮：插话只并进它（Agent 自己开的一轮各家不保证收下，等它做完再开；自己报每一轮的那家插不进时会说）
    var steerable: Bool { turns.running && (reporter != nil || prompted == turn && promptRunning) }

    func nextChange() async throws {
        guard turns.running, connection?.isClosed == false else { return }
        try await changes.next()
    }

    private func begin() -> Int {
        turn += 1
        speak(nil)
        emit(.turnStarted)
        publish()
        return turn
    }

    private func finish(_ which: Int?, failure: String?, cut: Bool = false) {
        guard turns.running, which.map({ $0 == turn }) ?? true else { return }
        let stopping = turns.stopping
        let failure = stopping ? nil : failure ?? reported
        prompted = nil
        reported = nil
        if stopping || cut || failure != nil { speak(nil) }
        decline()
        for id in steers.ended() { emit(.received(id)) }
        if let failure { emit(.failed(failure)) }
        emit(.turnFinished)
        if let sessionID { onRecord?(sessionID, .ended(stopped: stopping)) }
        changes.happened()
        publish()
        if agentTurnNext {
            agentTurnNext = false
            beginStranded()
        }
    }

    private func beginStranded() {
        _ = begin()
        for id in steers.takeStranded() { emit(.received(id)) }
    }

    private func decline() {
        for (request, ask) in pending { connection?.respond(to: request, result: ask.withdrawn) }
        pending = []
    }

    func emit(_ event: TurnEvent) {
        guard turns.apply(event) else { return }
        brain?.emit(event)
        if let id { bridge?.show(event, in: id) }
    }

    func publish() {
        guard let id else { return }
        bridge?.update(id) {
            turns.facts.publish(to: &$0)
            $0.commands = commands
        }
    }

    private func speak(_ next: DraftParts?) {
        guard next != nil || draft != nil else { return }
        draft = next
        emit(.speaking(next?.draft))
    }

    private func noteContext(used: Int, window: Int?) {
        guard used > 0, used != contextUsed || window != contextWindow else { return }
        contextUsed = used
        contextWindow = window
        emit(.context(used: used, window: window))
    }

    /// 这个会话的通知。MCP 服务连上的通知不论哪个会话都认：它可能先于 `session/new` 的回应到，进程里也只有这一个会话在开。
    private func notified(_ method: String, _ params: JSONValue) {
        if method == "session/update", let id = params["sessionId"]?.string, let update = params["update"] { onRecord?(id, .update(update)) }
        guard !loading else { return }
        let mine = sessionID != nil && params["sessionId"]?.string == sessionID
        if mine, method == "session/update", let update = params["update"] { updated(update) }
        for signal in dialect.signals(method, params) {
            if case .mcp(let failure) = signal {
                settleMCP(failure.map { .failure(.rejected(String(localized: "无法连接 CuePad 的工具：\($0)"))) } ?? .success(()))
            } else if mine {
                apply(signal)
            }
        }
        if mine { publish() }
    }

    private func apply(_ signal: ACPSignal) {
        switch signal {
        case .turnStarted:
            if !turns.running {
                _ = begin()
            } else if prompted == turn, !promptRunning {
                promptRunning = true
                changes.happened()
            }
        case .running(let delivery): emit(.received(delivery))
        case .turnFinished(let failure):
            guard turns.running, prompted == turn else { return finish(nil, failure: failure) }
            reported = failure
            promptRunning = false
        case .began(let opener, let asks):
            turns.began(opener, asks: asks) { finish(nil, failure: nil, cut: true) }
            _ = begin()
        case .rested(let failure, let cut): finish(nil, failure: failure, cut: cut)
        case .context(let used): noteContext(used: used, window: contextWindow)
        case .dispatched: turns.asked()
        case .claimed(let claim): if let id = steers.claimed(claim) { emit(.received(id)) }
        case .stranded(let text):
            steers.strand(text)
            if turns.running { agentTurnNext = true } else { beginStranded() }
        case .mcp: break
        }
    }

    private func updated(_ update: JSONValue) {
        switch update["sessionUpdate"]?.string {
        case "agent_message_chunk":
            guard turns.running, let text = update["content"]?["text"]?.string else { return }
            if !dialect.prints(update) { worked() }
            var parts = draft ?? DraftParts()
            parts.append(text, to: 0)
            speak(parts)
            turns.facts.work(.thinking)
        case "agent_thought_chunk":
            guard turns.running else { return }
            worked()
            turns.facts.work(.thinking)
        case "tool_call":
            guard turns.running else { return }
            worked()
            speak(nil)
            let (name, input) = dialect.step(update)
            emit(.tool(id: update["toolCallId"]?.string ?? "", name: name, arguments: String(decoding: input.data, as: UTF8.self)))
            toolSettled(update)
        case "tool_call_update":
            toolSettled(update)
        case "available_commands_update":
            commands = (update["availableCommands"]?.array ?? []).compactMap { command in
                guard let name = command["name"]?.string else { return nil }
                return SlashCommand(
                    name: name, summary: command["description"]?.string.map { $0.clipped(ToolDetail.limit) }, source: .known(.builtin),
                    hint: command["input"]?["hint"]?.string)
            }
        case "config_option_update":
            if let updated = update["configOptions"]?.array { adopt(options: updated) }
        case "session_info_update":
            if let title = update["title"]?.string, let id { bridge?.update(id) { $0.name = title } }
        case "usage_update":
            if let used = update["used"]?.int { noteContext(used: used, window: update["size"]?.int ?? contextWindow) }
        default:
            break
        }
    }

    /// 模型干起活了。自己报每一轮的那家不从这里看：是哪一句让它干的由它报（`ACPSignal.began`）
    private func worked() {
        if reporter == nil { turns.asked() }
    }

    private func toolSettled(_ update: JSONValue) {
        guard let status = update["status"]?.string, status == "completed" || status == "failed" else { return }
        emit(.toolDone(id: update["toolCallId"]?.string ?? "", result: dialect.toolResult(update), failed: status == "failed"))
    }

    private func asked(_ method: String, _ params: JSONValue, request: JSONValue) -> Bool {
        guard params["sessionId"]?.string == sessionID else { return false }
        let isPermission = method == "session/request_permission"
        guard let ask = isPermission ? AgentAsk.permission(params, agent: agent, dialect: dialect) : dialect.ask(method, params) else { return false }
        if brain != nil {
            connection?.respond(to: request, result: isPermission && brainSetup?.config.mcp.isEmpty == false ? AgentAsk.allowed(params, always: true) ?? ask.withdrawn : ask.withdrawn)
            return true
        }
        // 替你放行的 cuepad 命令只答“这一次”：对方只给“总是允许”时照常问你，那一项可能让往后别的命令也不再问
        if isPermission, preapproves(params), let once = AgentAsk.allowed(params, always: false) {
            connection?.respond(to: request, result: once)
            return true
        }
        pending.append((request, ask.presented()))
        publish()
        return true
    }

    /// CuePad 命令行里不用批准的命令（`SessionBrief.preapproves`）。只认跑命令的工具（ACP 的 `kind` 是 `execute`），命令取它原始参数里的 `command`
    /// （Grok 1.0.92 实测：`run_terminal_command` 如此报）。不经 `dialect.tool` 取：它把 Grok 经 `use_tool` 调的 MCP 工具换成那个工具与它的参数，
    /// 用户装的哪个 MCP 工具有个叫 `command` 的参数，就会被当成命令。不这样报的照常问。
    private func preapproves(_ params: JSONValue) -> Bool {
        let call = params["toolCall"] ?? [:]
        guard call["kind"]?.string == "execute", let command = call["rawInput"]?["command"]?.string, let brief, let cwd else { return false }
        return brief.preapproves(command, writable: SessionBrief.writable(in: cwd))
    }

    private func ended() {
        changes.happened()
        turns.closed()
        if mcp == nil { settleMCP(.failure(.notRunning)) }
        if let id { bridge?.detach(id, reason: .closed(reason: "quit")) }
        if let brain, let process = connection?.process {
            Task { brain.exited(await process.exited()) }
        }
    }
}
#endif
