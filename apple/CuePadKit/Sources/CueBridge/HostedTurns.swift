#if os(macOS)
import CueStore
import Foundation

/// CuePad 托管的会话（与同一套代码开的大脑）的一轮，唯一的一处：各家只把协议翻成 `TurnEvent` 交给 `apply`，一轮的开始、做什么、
/// 结束与出错只在这里改进 `facts`。
/// - 在跑时说一句是换轮（`send`）：先停下这一轮（各家的 `stop` 只发出停止，收尾由这里等，至多 `AgentTimeouts.stop`），被停下的那一轮
///   收尾不报歇下，紧接着由这句开的一轮接上；停不下、被取消或交不出时才歇下。所以每句话只开一轮，两轮之间不会多一次"做完了"的提示。
/// - 一句话的换轮到它交出为止；交出时上一轮已收尾、这句的开始还没到（OpenCode、Codex 的开始从事件流晚到），就到下一次开始为止。
/// - 停下（`abort`）结束所有换轮、取消还在停上一轮的，自己那一段不可取消；被要求停下的这一轮收尾不算出错（`stopping`，到下一轮开始为止）。
/// - 开轮者只在 CuePad 交的话说成、或他在 CuePad 之外说的一句被收下（`saidElsewhere`，OpenCode 的别的客户端）时换。Agent 自己开的轮
///   （Claude Code 后台的活做完、CuePad 补话重做、Codex 叫醒父会话、ACP 里 Agent 自己开跑的一句、接上时还在跑的一轮）不换：
///   它们在接着做先前交下的事。别的会话问的那句只借用到会话下一次歇下（`asked`），之后再开的一轮回到会话的那位。
@MainActor
final class HostedTurns {
    enum Phase {
        case idle
        case running
        case handedOver
    }

    var facts = SessionFacts()
    private(set) var phase: Phase = .idle
    private(set) var stopping = false
    private var stopRequests = 0
    private enum Handover { case halting, delivering, awaitingStart }
    private var handovers: [(token: UUID, step: Handover)] = []
    private var failure: String?
    /// 开轮者只由这几样算出，不存"换之前的"：交出中的话（`claims`，按开始交出的先后编号）、会话是谁的（`owner`）、
    /// 别的会话问的那一段（`asked`），取编号最大的。没交出、被拒收的从交出中拿掉就回到后两样，盖不到别的还在交的话上；
    /// 同伴那一段拿掉就是归还，会话的那位一直没被盖过。
    private struct Claim {
        let order: Int
        let opener: TurnOpener
        let asked: Bool
        /// 交出中见到过一轮开始（开始可能早于交出返回就报来）
        var started = false
    }
    private var claims: [Claim] = []
    /// 他或 Cue：说成了的话里开始交出最晚的那句，或他在 CuePad 之外说的那句。
    private var owner: (order: Int, opener: TurnOpener?) = (0, nil)
    /// 别的会话问的那句说成了起，到会话下一次歇下之后再开一轮为止（`ran`：这一段里开过轮，之后的歇下算这一段的）。
    private var asked: (order: Int, opener: TurnOpener, ran: Bool)?
    private var orders = 0
    private var tools: Set<String> = []
    private let ends: Occurrences
    private let stopPhase = StopPhase()
    var onChange: () -> Void = {}

    init(timing: Timing = .system) {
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
            handovers.removeAll { $0.step == .awaitingStart }
            beginTurn(settledBefore: facts.state.state == .settled)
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
            owner = (orders, TurnOpener(delivery: UUID(), cue: false))
            asked = nil
            updateOpener()
        case .speaking, .context, .received, .exited:
            break
        }
        return true
    }

    /// 一轮开始：同伴那一段开过轮、在这之前歇下了就拿掉。会话这里还没有过那位的（CuePad 开出、接上之后没交过话）算他的、
    /// 给一个新的轮号：留空的话 CuePad 沿用库里的同伴那句，他之后的活都不推。
    private func beginTurn(settledBefore: Bool) {
        for index in claims.indices { claims[index].started = true }
        guard let current = asked else { return }
        if current.ran, settledBefore {
            asked = nil
            if owner.opener == nil { owner.opener = TurnOpener(delivery: UUID(), cue: false) }
        } else {
            asked?.ran = true
        }
        updateOpener()
    }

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
    /// `asked`：这句是别的会话问的（`SendPolicy.peer`），只借用到会话下一次歇下。
    func send(
        opener: TurnOpener?, asked: Bool = false, stop: @escaping @MainActor () async throws -> Void, deliver: () async throws -> Void
    ) async throws {
        try await send(opener: opener, asked: asked, stop: stop) { handed in
            try await deliver()
            handed()
        }
    }

    /// 同上，交出之后还要等别的（Claude Code 等确认收下要等这一轮做完）：写出这句的那一刻调 `handed`。
    /// 停不下在跑的那一轮（停止被拒、等不到收尾）抛 `previousTurnRunning`：这句确定没交出。
    func send(
        opener: TurnOpener?, asked: Bool = false, stop: @escaping @MainActor () async throws -> Void,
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
        } catch let error as CancellationError {
            throw error
        } catch {
            throw BridgeError.rejected(RejectReason.previousTurnRunning.rawValue)
        }
        step(token, to: .delivering)
        orders += 1
        let order = orders
        if let opener {
            claims.append(Claim(order: order, opener: opener, asked: asked))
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
        guard let index = claims.firstIndex(where: { $0.order == order }) else { return }
        let claim = claims.remove(at: index)
        if landed, order > max(owner.order, asked?.order ?? 0) {
            if claim.asked {
                asked = (order, claim.opener, ran: claim.started)
            } else {
                (owner, asked) = ((order, claim.opener), nil)
            }
        }
        publishOpener()
    }

    private func publishOpener() {
        if updateOpener() { onChange() }
    }

    /// 编号最大的那个（交出中的、同伴那一段、会话的那位）。改了交回 true；`apply` 里改的随它的返回值发出，不另发。
    @discardableResult
    private func updateOpener() -> Bool {
        let held = [claims.last.map { ($0.order, $0.opener) }, asked.map { ($0.order, $0.opener) }, owner.opener.map { (owner.order, $0) }]
        let opener = held.compactMap(\.self).max { $0.0 < $1.0 }?.1
        guard facts.turnOpener != opener else { return false }
        facts.turnOpener = opener
        return true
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
        stopPhase.cancelAll()
        settleIfOrphaned()
        try await stopPhase.run(cancellable: false) { [self] in try await halt(stop, of: turn) }
    }

    private var runningTurn: Int? { phase == .running ? ends.count : nil }

    private func step(_ token: UUID, to step: Handover) {
        if let index = handovers.firstIndex(where: { $0.token == token }) { handovers[index].step = step }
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
        handovers.removeAll { $0.step == .awaitingStart }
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
        handovers.removeAll { $0.step == .awaitingStart }
        if !handingOver {
            phase = .idle
            facts.running = false
        }
    }
}
#endif
