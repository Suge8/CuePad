#if os(macOS)
import CueStore
import Foundation

/// CuePad 托管的会话（与同一套代码开的大脑）的一轮，唯一的一处：各家只把协议翻成 `TurnEvent` 交给 `apply`，一轮的开始、做什么、
/// 结束与出错只在这里改进 `facts`。
/// - 在跑时说一句是换轮（`send`）：先停下这一轮（各家的 `stop` 只发出停止，收尾由这里等，至多 `AgentTimeouts.stop`），被停下的那一轮
///   收尾不报歇下，紧接着由这句开的一轮接上；停不下、被取消或交不出时才歇下。所以每句话只开一轮，两轮之间不会多一次"做完了"的提示。
/// - Cue 说的不停它，并进在跑的这一轮（`join`）；还没读到这一轮就停下的，他下次开口时读到：多数家自己留着，停下就丢的、停下后会接着办它的，
///   由那家改写成只记进会话的一句（`unread`、`forget`）。
/// - 一句话的换轮到它交出为止；交出时上一轮已收尾、这句的开始还没到（OpenCode、Codex 的开始从事件流晚到），就到下一次开始为止。
/// - 每一轮自己报的那家（dsh，`ACPTurnReporter`）不用先停：直接交出（`hand`），哪一句开始办了、让不让模型干活由它报（`began`）。
/// - 停下（`abort`）结束所有换轮、取消还在停上一轮的，自己那一段不可取消；被要求停下的这一轮收尾不算出错（`stopping`，到下一轮开始为止）。
/// - 开轮者只在 CuePad 交的话说成、或他在 CuePad 之外说的一句被收下（`saidElsewhere`，OpenCode 的别的客户端，算他的、
///   新的轮号）时换；Agent 自己开的轮不换。斜杠命令 Agent 可能自己就办完，模型干起活来才算它开的；在那之前活也是它的（`command`）。
@MainActor
final class HostedTurns {
    enum Phase {
        case idle
        case running
        case handedOver
    }

    var facts = SessionFacts()
    private(set) var phase: Phase = .idle {
        didSet {
            if phase == .idle { command = nil }
            updateOpener()
        }
    }
    private(set) var stopping = false
    private var stopRequests = 0
    private enum Handover { case halting, delivering, awaitingStart }
    private var handovers: [(token: UUID, step: Handover)] = []
    private var failure: String?
    /// 开轮者只由这两样算出，不存"换之前的"：交出中的话（`claims`，按开始交出的先后编号），与说成了的最晚那句（`said`）。
    /// 开轮者是两者里编号最大的；没交出、被拒收的从交出中拿掉就回到 `said`，盖不到别的还在交的话上。
    private var claims: [(order: Int, opener: TurnOpener)] = []
    private var said: (order: Int, opener: TurnOpener?) = (0, nil)
    /// 最晚交出的斜杠命令：活是它的（`facts.command`），到会话歇下或之后又说了话为止——连着两条命令交接的那一下还是前一条的，中间不算歇过。
    /// 模型干起活来（`asked`）才算说了一句、算它开的轮。
    private var command: (order: Int, opener: TurnOpener)?
    /// 交给每一轮自己报的那家、它还没回话的（`hand`），按交出的先后
    private var unanswered: [(order: Int, opener: TurnOpener)] = [] {
        didSet {
            facts.handed = unanswered.last?.opener
            onChange()
        }
    }
    /// 并进了在跑那一轮、还没被收下的（`join`）
    private struct Joined {
        let order: Int
        let message: SessionMessage
        let opener: TurnOpener
        /// 并进的那一轮何时开的
        let turn: Date?
    }
    private var joining: [UUID: Joined] = [:]
    private var orders = 0
    private var tools: Set<String> = []
    /// 交出的那一轮报来了开始，或不会来了（停下、断开、重连后没在跑）
    private let starts: Occurrences
    private let ends: Occurrences
    private let stopPhase = StopPhase()
    var onChange: () -> Void = {}

    init(timing: Timing = .system) {
        starts = Occurrences(timeout: AgentTimeouts.ack, timing: timing, timeoutError: BridgeError.ackTimeout)
        ends = Occurrences(timeout: AgentTimeouts.stop, timing: timing, timeoutError: BridgeError.ackTimeout)
    }

    var running: Bool { phase == .running }

    var handingOver: Bool { !handovers.isEmpty }

    @discardableResult
    func apply(_ event: TurnEvent, at time: Date = .now) -> Bool {
        switch event {
        case .turnStarted:
            guard phase != .running else { return false }
            phase = .running
            (stopping, stopRequests) = (false, 0)
            failure = nil
            tools = []
            stopAwaitingStart()
            facts.startTurn(at: time)
        case .tool(let id, let name, let arguments):
            guard phase == .running else { return false }
            tools.insert(id)
            facts.work(.tool, detail: ToolDetail.line(name, JSONValue.parse(Data(arguments.utf8))))
        case .toolDone(let id, _, _):
            guard phase == .running else { return false }
            tools.remove(id)
            if tools.isEmpty { facts.work(.thinking) }
        case .failed(let text):
            guard phase == .running else { return false }
            failure = text
        case .turnFinished:
            guard phase == .running else { return false }
            finish()
        case .saidElsewhere:
            orders += 1
            said = (orders, TurnOpener(delivery: UUID(), cue: false))
            updateOpener()
        case .received(let id):
            guard let joined = joining.removeValue(forKey: id), joined.turn != facts.turnStartedAt else { break }
            land(joined.order, joined.opener)
            updateOpener()
        case .speaking, .context, .exited:
            break
        }
        return true
    }

    /// Cue 的话并进在跑的这一轮，不停它，开轮者不变；歇着交回 false，由它开新一轮（`send`）。`hand` 交回 false 是这家、这会儿并不进去；
    /// 有一句正要接手的，这一轮马上就停，也不并。
    /// 赶上这一轮收尾、Agent 拿它另开了一轮的（Claude Code、OpenCode），那一轮才是它开的；其间他又说了话的，仍是他开的（`received`）。
    func join(_ message: SessionMessage, hand: () async throws -> Bool) async throws -> Bool {
        guard message.policy == .cue, busy else { return false }
        if running, !handingOver, unanswered.allSatisfy({ $0.opener == facts.turnOpener }) {
            orders += 1
            var handed = false
            defer { if !handed, let opener = message.opener { joining[opener.delivery] = nil } }
            if let opener = message.opener { joining[opener.delivery] = Joined(order: orders, message: message, opener: opener, turn: facts.turnStartedAt) }
            handed = try await hand()
            if handed { return true }
        }
        guard !busy else { throw BridgeError.rejected(.busy) }
        return false
    }

    private var busy: Bool { phase != .idle || handingOver || !unanswered.isEmpty }

    /// 以这句开新一轮时算谁开的：会话歇着等后台的活（子代理）做完，Cue 插的一句不换开轮者
    func opener(of message: SessionMessage) -> TurnOpener? {
        message.policy == .cue && facts.state.state.hasPendingWork ? nil : message.opener
    }

    /// 并进去还没被收下的几句
    var unread: [SessionMessage] { joining.values.sorted { $0.order < $1.order }.map(\.message) }

    /// 这句另记进会话，不用等它收下了
    func forget(_ said: SessionMessage) { if let opener = said.opener { joining[opener.delivery] = nil } }

    private func finish() {
        let failure = stopping ? nil : failure
        (stopping, stopRequests, self.failure, tools) = (false, 0, nil, [])
        if handingOver {
            phase = .handedOver
            facts.questions = []
            facts.work(.thinking)
        } else {
            phase = .idle
            facts.endTurn(failure: failure)
        }
        ends.happened()
    }

    /// 以一句话开新一轮：在跑就先停下（`stop` 发出停止），再 `deliver` 交出这句，它返回就算已交出；各家在交出时（或随后的事件）报这一轮开始。
    /// 开始交出前 `opener` 就成了开轮者（并进在跑的那一轮也是：这一轮从此算它的）：开始与停下可能早于交出返回就报来（Codex 的
    /// `turn/start`），得已经带着它。没交出、或交出后明确被拒收（`BridgeError.refused`，托管的 Claude Code）就拿掉它：开轮者回到
    /// 说成了的最晚那句，或别的还在交的更晚的一句（`claims`）。
    /// 停上一轮那一段可被 `abort` 取消；交出之后不取消：话已交出，取消会把收下的话误报成未确认。
    /// `opens`：交出就算说了一句。Agent 自己办的斜杠命令（/compact）、交出时不知道会不会让模型干活的给 false，模型干起活来报 `asked` 才算。
    /// 它那一轮报来开始才返回：开始从事件流晚到的（OpenCode；Codex 的压缩），先返回的话紧跟着的一句还当会话歇着，Cue 的另开一轮、打断他刚交出的，
    /// 他的停不下它、被 Codex 拒收。等不到开始也算交出了。
    func send(opener: TurnOpener?, opens: Bool, stop: @escaping @MainActor () async throws -> Void, deliver: () async throws -> Void) async throws {
        try await send(opener: opener, opens: opens, stop: stop) { handed in
            let before = starts.count
            try await deliver()
            handed()
            if phase != .running { try? await starts.wait(after: before) }
        }
    }

    /// 同上，交出之后还要等别的（Claude Code 等确认收下要等这一轮做完）：写出这句的那一刻调 `handed`。
    /// 这句确定没交出的：停不下在跑的那一轮（停止被拒、等不到收尾）抛 `previousTurnRunning`，停上一轮时他按了停止抛 `stopped`。
    func send(
        opener: TurnOpener?, opens: Bool, stop: @escaping @MainActor () async throws -> Void,
        deliver: (_ handed: () -> Void) async throws -> Void
    ) async throws {
        let turn = runningTurn
        let token = UUID()
        handovers.append((token, .halting))
        defer {
            if handovers.contains(where: { $0.token == token && $0.step != .awaitingStart }) { handovers.removeAll { $0.token == token } }
            settleIfOrphaned()
        }
        do {
            try await stopPhase.run { [self] in try await halt(stop, of: turn) }
        } catch let error where error is CancellationError || error as? BridgeError == .rejected(.stopped) {
            throw error
        } catch {
            throw BridgeError.rejected(.previousTurnRunning)
        }
        step(token, to: .delivering)
        orders += 1
        let order = orders
        if let opener {
            if opens { claims.append((order, opener)) } else { command = (order, opener) }
            publishOpener()
        }
        var handedOut = false
        do {
            try await deliver { [self] in
                handedOut = true
                guard handovers.contains(where: { $0.token == token && $0.step == .delivering }) else { return }
                if phase == .handedOver { step(token, to: .awaitingStart) } else { handovers.removeAll { $0.token == token } }
                settleIfOrphaned()
            }
            settle(order, said: true)
        } catch {
            var refused = false
            if case .refused? = error as? BridgeError { refused = true }
            settle(order, said: handedOut && !refused)
            throw error
        }
    }

    private func settle(_ order: Int, said landed: Bool) {
        if command?.order == order, !landed || phase == .idle { command = nil }
        if let index = claims.firstIndex(where: { $0.order == order }) {
            let claim = claims.remove(at: index)
            if landed { land(claim.order, claim.opener) }
        }
        publishOpener()
    }

    private func land(_ order: Int, _ opener: TurnOpener) {
        if order > said.order { said = (order, opener) }
    }

    /// 模型干起活了：在跑的若是斜杠命令那一轮，从此算它开的。
    func asked() {
        guard let command else { return }
        self.command = nil
        land(command.order, command.opener)
        publishOpener()
    }

    private func publishOpener() {
        if updateOpener() { onChange() }
    }

    /// 改了交回 true；`apply` 里改的随它的返回值发出，不另发。
    @discardableResult
    private func updateOpener() -> Bool {
        let claim = claims.last.flatMap { $0.order > said.order ? $0 : nil }, latest = claim?.order ?? said.order
        let opener = claim?.opener ?? said.opener, doing = command.flatMap { $0.order > latest ? $0.opener : nil }
        guard (facts.turnOpener, facts.command) != (opener, doing) else { return false }
        (facts.turnOpener, facts.command) = (opener, doing)
        return true
    }

    /// 每一轮自己报的那家：直接交出，交回的闭包等它回话了（开始办了、没收下、连接断了）再调。没回话的随时会接手，这边等不到、不等了也一样，
    /// 到那时为止 Cue 不插进来（`facts.handed`）。开轮者不在这里换：谁开的等它报（`began`）。
    func hand(_ opener: TurnOpener?) -> @MainActor () -> Void {
        guard let opener else { return {} }
        orders += 1
        let order = orders
        unanswered.append((order, opener))
        return { [self] in unanswered.removeAll { $0.order == order } }
    }

    /// 它报来新的一轮，紧接着就开始：在跑的到此为止（`end` 收它的尾），中间不歇下。`opener` 是哪句话、哪条命令开的，它自己醒来的没有；
    /// `asks`：让模型干活了，从此算它开的；不然是条命令，模型还没为它干活，活先是它的。
    func began(_ opener: TurnOpener?, asks: Bool, end: () -> Void) {
        let token = UUID()
        handovers.append((token, .delivering))
        end()
        handovers.removeAll { $0.token == token }
        command = nil
        guard let opener else { return }
        orders += 1
        if asks { said = (orders, opener) } else { command = (orders, opener) }
    }

    func open(_ deliver: () async throws -> Void) async -> Bool {
        let seen = ends.count
        do {
            try await deliver()
        } catch {
            guard phase == .idle, ends.count == seen else { return true }
            facts.endTurn(failure: error.localizedDescription)
            return false
        }
        return true
    }

    func abort(stop: @escaping @MainActor () async throws -> Void) async throws {
        let turn = runningTurn
        handovers = []
        starts.happened()
        stopPhase.cancelAll()
        settleIfOrphaned()
        try await stopPhase.run(cancellable: false) { [self] in try await halt(stop, of: turn) }
    }

    private var runningTurn: Int? { phase == .running ? ends.count : nil }

    private func step(_ token: UUID, to step: Handover) {
        if let index = handovers.firstIndex(where: { $0.token == token }) { handovers[index].step = step }
    }

    private func stopAwaitingStart() {
        handovers.removeAll { $0.step == .awaitingStart }
        starts.happened()
    }

    private func settleIfOrphaned() {
        if !handingOver, phase == .handedOver { settle() }
    }

    /// `turn` 是停止发出时抓到的在跑那一轮：停止段排队期间它已收尾（Agent 可能紧接着开了下一轮）就过期了，不发给 Agent。
    /// 已经发出、在路上时换了轮的管不到（ACP 与 Claude Code 的停止不带轮次，落在当前这一轮上）。
    /// 没抓到（歇着、换轮的话已交出）也照发、不等：开始从事件流晚到的（OpenCode、Codex）这时可能已在跑，在不在跑由各家判断，
    /// 不发的话停止报成功、这一轮照跑，再说一句也会并进它。
    private func halt(_ stop: () async throws -> Void, of turn: Int?) async throws {
        guard let turn else { return try await stop() }
        guard runningTurn == turn else { return }
        stopping = true
        stopRequests += 1
        let seen = ends.count
        do {
            try await stop()
        } catch {
            if ends.count == seen {
                stopRequests -= 1
                if stopRequests == 0 { stopping = false }
            }
            throw error
        }
        try await ends.wait(after: seen)
    }

    private func settle() {
        phase = .idle
        facts.endTurn()
        onChange()
    }

    func closed() {
        phase = .idle
        joining = [:]
        stopAwaitingStart()
        ends.happened()
    }

    func reconcile(runningSince start: Date?, failure: String?) {
        tools = []
        if phase == .running {
            if let start, start <= facts.turnStartedAt ?? .distantPast { return facts.startTurn(at: start) }
            self.failure = failure
            finish()
        } else if phase == .idle {
            facts.failure = failure
        }
        if let start {
            apply(.turnStarted, at: start)
            return
        }
        stopAwaitingStart()
        if !handingOver {
            phase = .idle
            facts.running = false
        }
    }
}
#endif
