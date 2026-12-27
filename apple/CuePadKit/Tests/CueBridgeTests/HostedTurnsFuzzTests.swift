#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

/// 重放或加量（xcodebuild 只把 TEST_RUNNER_ 前缀的变量带进测试进程）：
/// `TEST_RUNNER_CUEPAD_TURN_FUZZ_SEEDS=1234`（一个）或 `=1-5000`（一段），`TEST_RUNNER_CUEPAD_TURN_FUZZ_STEPS=400`。
@MainActor
@Suite struct HostedTurnsFuzzTests {
    static let environment = ProcessInfo.processInfo.environment
    static let seeds: [UInt64] = {
        let bounds = (environment["CUEPAD_TURN_FUZZ_SEEDS"] ?? "1-200").split(separator: "-").compactMap { UInt64($0) }
        return bounds.count == 2 ? Array(bounds[0]...bounds[1]) : bounds
    }()
    static let steps = environment["CUEPAD_TURN_FUZZ_STEPS"].flatMap { Int($0) } ?? 120

    @Test func sayingStoppingAndLateEventsInAnyOrderKeepTheTurnTrue() async {
        let deadline = ContinuousClock.now + conditionBudget
        for seed in Self.seeds {
            let run = TurnFuzz(seed: seed, stuckAfter: deadline)
            await run.play(steps: Self.steps)
            guard let broken = run.broken else { continue }
            Issue.record("种子 \(seed)：\(broken)\n\(run.trace.suffix(40).joined(separator: "\n"))")
            return
        }
    }
}

@MainActor
private final class TurnFuzz {
    enum Wire { case started, failed(String), finished }
    enum Verdict { case accepted, rejected, handed, dropped, refused }

    final class Call {
        let id: Int
        let opener: TurnOpener?
        /// 说的话；false 是 Agent 自己办完的斜杠命令：它那一轮活是它的，从不算它开的
        let opens: Bool
        let shown: Int?
        let agentTurn: Int?
        let openerBefore: TurnOpener?
        var alone: Bool
        var parked = false
        var handed = false
        var disturbed = false
        var settledMeanwhile = false
        /// 交出了、在等它那一轮报来开始才返回（`HostedTurns.send` 不带 `handed` 的那种）
        var awaitsStart = false
        var done = false
        /// 第几个开始交出的（停完上一轮、进到交出这一步的先后）
        var order: Int?
        /// 要停的、等着收尾的那一轮：按下时看到的；自己接手的那家是停止发出时的
        var aimed: Int?

        init(id: Int, opener: TurnOpener?, opens: Bool, shown: Int?, agentTurn: Int?, openerBefore: TurnOpener?, alone: Bool) {
            (self.id, self.opener, self.opens, self.shown, self.agentTurn, self.openerBefore, self.alone) = (id, opener, opens, shown, agentTurn, openerBefore, alone)
            aimed = shown
        }

        var says: Bool { opener != nil }
    }

    struct Gate {
        let call: Call
        let stops: Bool
        let pass: CheckedContinuation<Verdict, Never>
    }

    struct Stops {
        var inFlight = 0
        var accepted = false
    }

    private let clock = ManualTiming()
    private let turns: HostedTurns
    /// 这一家自己接手：说一句不先停，直接交出，它当场换轮
    private let takesOver: Bool
    private var rng: UInt64
    private var agentTurn: Int?
    private var agentTurns = 0
    private var agentFailure: String?
    private var wire: [(turn: Int, event: Wire)] = []
    private var shown: Int?
    private var failures: [Int: String] = [:]
    private var stops: [Int: Stops] = [:]
    private var halted: Set<Int> = []
    private var calls: [Call] = []
    private var gates: [Gate] = []
    private var refusals: [(turn: Int, call: Call, said: CheckedContinuation<Void, Never>)] = []
    private var justCalled = false
    /// 会话此刻是谁的：说成了的话里开始交出最晚的那句（这边自己记，不读被测的）；没有话在交时开始的一轮归它
    private var owner: (order: Int, opener: TurnOpener)?
    private var delivering = 0
    /// 交出了一句、它的那一轮还没开始：下一次开始是它的
    private var owed = false
    /// 等开始的几回等到头：报来了开始，或不会来了（停下、断线后重连、进程没了）
    private var starts = 0
    private var racing = false
    private let deadline: ContinuousClock.Instant
    private var exited = false
    private(set) var trace: [String] = []
    private(set) var broken: String?

    init(seed: UInt64, stuckAfter deadline: ContinuousClock.Instant) {
        rng = seed
        takesOver = seed % 3 == 0
        self.deadline = deadline
        turns = HostedTurns(timing: clock.timing)
    }

    private func roll(_ n: Int) -> Int {
        rng &+= 0x9E37_79B9_7F4A_7C15
        var z = rng
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Int((z ^ (z >> 31)) % UInt64(n))
    }

    private func fail(_ what: String) {
        if broken == nil { broken = what }
    }

    private var open: [Call] { calls.filter { !$0.done } }

    func play(steps: Int) async {
        for _ in 0..<steps where broken == nil {
            justCalled = false
            step()
            if justCalled, roll(2) == 0 {
                racing = true
                Task {
                    while !wire.isEmpty, roll(3) != 0 { deliverEvent() }
                    racing = false
                }
            }
            await quiesce()
            check()
        }
        exited = roll(2) == 0
        if exited {
            trace.append("Agent 进程没了")
            (agentTurn, wire, shown) = (nil, [], nil)
            stopAwaitingStart()
            turns.closed()
            sayRefusals(through: agentTurns)
            await quiesce()
            check()
        }
        while broken == nil, !gates.isEmpty || !wire.isEmpty || agentTurn != nil {
            if !gates.isEmpty {
                pass(0, gates[0].stops ? (exited ? .rejected : .accepted) : (exited ? .dropped : .handed))
            } else if !wire.isEmpty {
                deliverEvent()
            } else {
                agentFinishes(failure: nil)
            }
            await quiesce()
            check()
        }
        guard broken == nil else { return }
        if !open.isEmpty { fail("都歇下了还有没返回的：\(open.map(\.id))") }
        if turns.running || turns.handingOver || !exited && (turns.stopping || turns.facts.running) { fail("Agent 歇着，这边还没歇：\(turns.phase)") }
    }

    private func step() {
        var moves: [(weight: Int, move: () -> Void)] = [(3, agentActs), (1, reconcile)]
        if open.filter(\.says).count < 2 { moves.append((3, say)) }
        if open.filter({ !$0.says }).isEmpty { moves.append((1, abort)) }
        if !wire.isEmpty { moves.append((5, deliverEvent)) }
        if !gates.isEmpty { moves.append((5, passAGate)) }
        if !open.isEmpty { moves.append((1, tick)) }
        var pick = roll(moves.reduce(0) { $0 + $1.weight })
        for (weight, move) in moves {
            if pick < weight { return move() }
            pick -= weight
        }
    }

    // MARK: 你这边

    private func say() {
        let opener = TurnOpener(delivery: UUID(), cue: false), opens = roll(3) != 0, waits = roll(2) == 0
        let others = open.filter(\.says)
        for other in others { other.alone = false }
        let call = begin(opener: opener, opens: opens, alone: others.isEmpty)
        trace.append("\(opens ? "说" : "命令") #\(call.id)（看到的轮 \(shown.map(String.init) ?? "无")）")
        let deliver: @MainActor (() -> Void) async throws -> Void = { [self] handed in
            if (opens ? turns.facts.turnOpener : turns.facts.command) != opener { fail("#\(call.id) 开始交出时活还不是它的") }
            delivering += 1
            call.order = delivering
            let before = starts
            switch await park(call, stops: false) {
            case .refused where agentTurn == nil && !waits:
                call.handed = true
                owed = true
                handed()
                agentStarts()
                let refusal = agentTurn!
                agentFinishes(failure: "出错")
                call.parked = true
                await withCheckedContinuation { refusals.append((refusal, call, $0)) }
                throw BridgeError.refused("没登录")
            case .handed, .refused:
                if takesOver { agentTakesOver() } else if agentTurn == nil { agentStarts() }
                call.handed = true
                owed = true
                handed()
                call.awaitsStart = waits && (takesOver || !turns.running) && starts == before
            default:
                throw BridgeError.rejected("没交出")
            }
        }
        let stop = takesOver ? nil : stop(for: call)
        Task {
            do {
                if waits { try await turns.send(opener: opener, opens: opens, stop: stop) { try await deliver {} } }
                else { try await turns.send(opener: opener, opens: opens, stop: stop, deliver: deliver) }
                if call.awaitsStart { fail("#\(call.id) 它那一轮还没报来开始就返回了") }
                said(call, refused: false)
            } catch {
                said(call, refused: error as? BridgeError == .refused("没登录"))
                trace.append("  #\(call.id) 没说成：\(error)")
            }
            call.done = true
        }
    }

    private func said(_ call: Call, refused: Bool) {
        let landed = call.handed && !refused
        if landed, call.opens, let order = call.order, let opener = call.opener, order > owner?.order ?? 0 { owner = (order, opener) }
        if call.alone, !landed || !call.opens, turns.facts.turnOpener != call.openerBefore { fail("#\(call.id) \(landed ? "是条命令" : "没说成")，开轮者却不是原来的") }
        if call.alone, landed, call.opens, turns.facts.turnOpener != call.opener { fail("#\(call.id) 说成了，开轮者不是它") }
        if !call.opens, !landed || turns.phase == .idle, turns.facts.command == call.opener { fail("命令 #\(call.id) \(landed ? "已经没有一轮在跑" : "没说成")，却还算在办") }
        if landed, call.shown != nil, !call.disturbed, call.settledMeanwhile { fail("#\(call.id) 在跑时说的一句：两轮之间多歇了一次") }
    }

    private func abort() {
        let call = begin(opener: nil, opens: false, alone: false)
        for other in open { other.disturbed = true }
        stopAwaitingStart()
        let asked = agentTurns
        trace.append("停 #\(call.id)（看到的轮 \(shown.map(String.init) ?? "无")，Agent 的轮 \(agentTurn.map(String.init) ?? "无")）")
        Task {
            do {
                try await turns.abort(takingAll: takesOver, stop: stop(for: call))
                if takesOver, let turn = agentTurn, turn <= asked { fail("#\(call.id) 停下报成了，按之前交出的第 \(turn) 轮照跑") }
                if let aimed = call.aimed, shown == aimed { fail("#\(call.id) 停下报成了，那一轮还显示在跑") }
                if call.shown == nil, let aimed = call.agentTurn, agentTurn == aimed { fail("#\(call.id) 停下报成了，Agent 那一轮照跑") }
            } catch {
                trace.append("  #\(call.id) 没停成：\(error)")
            }
            call.done = true
        }
    }

    private func begin(opener: TurnOpener?, opens: Bool, alone: Bool) -> Call {
        let call = Call(id: calls.count, opener: opener, opens: opens, shown: shown, agentTurn: agentTurn, openerBefore: turns.facts.turnOpener, alone: alone)
        calls.append(call)
        justCalled = true
        return call
    }

    private func stop(for call: Call) -> @MainActor () async throws -> Void {
        { [self] in
            if takesOver { call.aimed = shown } else if let aimed = call.aimed, shown != aimed { fail("#\(call.id) 的停止发给了它之后的一轮") }
            let during = shown
            if let during { stops[during, default: Stops()].inFlight += 1 }
            let verdict = await park(call, stops: true)
            if let during {
                stops[during]?.inFlight -= 1
                if verdict == .accepted { stops[during]?.accepted = true }
            }
            guard verdict == .accepted else { throw BridgeError.rejected("停不了") }
            if let turn = agentTurn {
                if call.aimed == turn { halted.insert(turn) }
                agentFinishes(failure: roll(2) == 0 ? "被打断" : nil)
            }
        }
    }

    private func park(_ call: Call, stops: Bool) async -> Verdict {
        call.parked = true
        return await withCheckedContinuation { gates.append(Gate(call: call, stops: stops, pass: $0)) }
    }

    private func passAGate() {
        let index = roll(gates.count)
        let verdicts: [Verdict] = gates[index].stops ? [.accepted, .accepted, .accepted, .rejected] : [.handed, .handed, .handed, .dropped, .refused]
        pass(index, verdicts[roll(verdicts.count)])
    }

    private func pass(_ index: Int, _ verdict: Verdict) {
        let gate = gates.remove(at: index)
        gate.call.parked = false
        trace.append("#\(gate.call.id) 的\(gate.stops ? "停止" : "交出")：\(verdict)")
        gate.pass.resume(returning: verdict)
    }

    private func tick() {
        trace.append("过了停止时限")
        for call in open { call.awaitsStart = false }
        clock.advance(AgentTimeouts.stop + .seconds(1))
    }

    // MARK: Agent 那边

    private func agentActs() {
        guard agentTurn != nil else {
            if roll(3) == 0 { agentStarts() }
            return
        }
        agentFinishes(failure: roll(2) == 0 ? "出错" : nil)
    }

    private func agentStarts() {
        agentTurns += 1
        agentTurn = agentTurns
        wire.append((agentTurns, .started))
    }

    /// 在跑的当场收尾、接着开这一句的。那一轮连开始都还没报到的，这边从没见过它（`ACPSession` 只接最后交出的那句）
    private func agentTakesOver() {
        if let turn = agentTurn {
            if turn == shown { agentFinishes(failure: nil) } else { wire.removeAll { $0.turn == turn } }
        }
        agentStarts()
    }

    private func agentFinishes(failure: String?) {
        let turn = agentTurn!
        agentTurn = nil
        agentFailure = failure.map { "第 \(turn) 轮\($0)" }
        if let agentFailure { wire.append((turn, .failed(agentFailure))) }
        wire.append((turn, .finished))
    }

    private func sayRefusals(through turn: Int) {
        for refusal in refusals where refusal.turn <= turn {
            refusal.call.parked = false
            refusal.said.resume()
        }
        refusals.removeAll { $0.turn <= turn }
    }

    private func started(_ turn: Int) -> Date { Date(timeIntervalSince1970: Double(turn)) }

    private func deliverEvent() {
        let (turn, event) = wire.removeFirst()
        trace.append("事件到：第 \(turn) 轮 \(event)")
        switch event {
        case .started:
            let began = turns.apply(.turnStarted, at: started(turn))
            if began { stopAwaitingStart() }
            if began, !owed, open.filter(\.says).isEmpty {
                if turns.facts.turnOpener != owner?.opener {
                    let now = calls.first { $0.opener != nil && $0.opener == turns.facts.turnOpener }
                    fail("第 \(turn) 轮是 Agent 自己开的，开轮者该是 \(owner == nil ? "空的" : "最后说成的那句")，却是\(now.map { "#\($0.id)" } ?? "别的")")
                }
                if turns.facts.command != nil { fail("第 \(turn) 轮是 Agent 自己开的，却还算在办完的命令头上") }
            }
            owed = false
            shown = turn
        case .failed(let text):
            turns.apply(.failed(text))
            failures[turn] = text
        case .finished:
            let quiet = !turns.handingOver
            turns.apply(.turnFinished)
            ended(turn, quiet: quiet)
        }
        watchSettle()
    }

    private func ended(_ turn: Int, quiet: Bool) {
        shown = nil
        sayRefusals(through: turn)
        guard quiet else { return }
        let asked = stops[turn].map { $0.accepted || $0.inFlight > 0 } ?? false
        if !asked, turns.facts.failure != failures[turn] {
            fail("第 \(turn) 轮没人叫停，收尾该显示 \(failures[turn] ?? "没出错")，显示的是 \(turns.facts.failure ?? "没出错")")
        }
        if halted.contains(turn), let shown = turns.facts.failure { fail("第 \(turn) 轮是被叫停的，收尾却显示出错：\(shown)") }
    }

    private func reconcile() {
        trace.append("断线后按快照对齐（Agent 的轮 \(agentTurn.map(String.init) ?? "无")）")
        for call in open { call.disturbed = true }
        if !turns.running || shown != agentTurn { stopAwaitingStart() }
        wire = []
        let missed = shown.flatMap { $0 == agentTurn ? nil : $0 }
        let quiet = !turns.handingOver
        if let missed { failures[missed] = agentFailure }
        turns.reconcile(runningSince: agentTurn.map(started), failure: agentTurn == nil ? agentFailure : nil)
        if agentTurn != nil { owed = false }
        if let missed, agentTurn == nil { ended(missed, quiet: quiet) }
        sayRefusals(through: agentTurns)
        shown = agentTurn
    }

    // MARK: 每步之后

    private func watchSettle() {
        guard !turns.facts.running else { return }
        for call in open { call.settledMeanwhile = true }
    }

    private func stopAwaitingStart() {
        starts += 1
        for call in open { call.awaitsStart = false }
    }

    private var waitsOnItsTurn: (Call) -> Bool { { [shown] in $0.awaitsStart || $0.aimed != nil && $0.aimed == shown } }

    /// 让出经主线程队列，不用 `Task.yield()`：它从主线程调要去全局线程池绕一圈，机器忙时一圈上毫秒（云端 64 个种子跑了 152 秒），
    /// 绕回来的先后也不定。所以落定只按状态认：没返回的要么停在 Agent 的答复上，要么在等它看到的那一轮收尾（钟上各有一个到停止时限的等待）。
    private func quiesce() async {
        while racing || !open.allSatisfy({ $0.parked || waitsOnItsTurn($0) }) || open.filter({ !$0.parked }).count != clock.sleeperCount {
            guard ContinuousClock.now < deadline else {
                return fail("没在等 Agent 答复、等的那一轮也收尾了，却没返回：\(open.filter { !$0.parked && !waitsOnItsTurn($0) }.map(\.id))")
            }
            await withCheckedContinuation { next in DispatchQueue.main.async { next.resume() } }
        }
    }

    private func check() {
        watchSettle()
        guard open.isEmpty, wire.isEmpty, !exited else { return }
        if turns.running != (agentTurn != nil) || turns.facts.running != (agentTurn != nil) || turns.handingOver {
            fail("Agent \(agentTurn == nil ? "歇着" : "在跑")，这边是 \(turns.phase)、\(turns.facts.running ? "显示在跑" : "显示歇着")")
        }
    }
}
#endif
