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
        let shown: Int?
        let agentTurn: Int?
        /// 别的会话问的（`cuepad ask`）：只借用到会话下一次歇下
        var asked = false
        var alone: Bool
        var parked = false
        var handed = false
        var disturbed = false
        var settledMeanwhile = false
        var done = false
        /// 第几个开始交出的（停完上一轮、进到交出这一步的先后）
        var order: Int?
        /// 交出中见到过一轮开始
        var sawStart = false

        init(id: Int, opener: TurnOpener?, shown: Int?, agentTurn: Int?, alone: Bool) {
            (self.id, self.opener, self.shown, self.agentTurn, self.alone) = (id, opener, shown, agentTurn, alone)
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
    /// 这边自己记、不读被测的：会话是谁的（说成了的他的话里开始交出最晚的那句；`nil` 的开轮者是同伴那一段歇下时会话还没有过的，
    /// 被测的给一个新的，第一次见到时记下），与别的会话问的那一段（`ran`：开过轮）。没有话在交时开始的一轮归 `expected`。
    private var owner: (order: Int, opener: TurnOpener?)?
    private var asked: (order: Int, opener: TurnOpener, ran: Bool)?
    private var expected: TurnOpener? { asked?.opener ?? owner?.opener }
    private var delivering = 0
    /// 交出了一句、它的那一轮还没开始：下一次开始是它的
    private var owed = false
    private var racing = false
    private let deadline: ContinuousClock.Instant
    private var exited = false
    private(set) var trace: [String] = []
    private(set) var broken: String?

    init(seed: UInt64, stuckAfter deadline: ContinuousClock.Instant) {
        rng = seed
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
        let opener = TurnOpener(delivery: UUID(), cue: false)
        let others = open.filter(\.says)
        for other in others { other.alone = false }
        let call = begin(opener: opener, alone: others.isEmpty)
        call.asked = roll(4) == 0
        trace.append("\(call.asked ? "别的会话问" : "说") #\(call.id)（看到的轮 \(shown.map(String.init) ?? "无")）")
        Task {
            do {
                try await turns.send(opener: opener, asked: call.asked, stop: stop(for: call)) { [self] handed in
                    if turns.facts.turnOpener != opener { fail("#\(call.id) 开始交出时开轮者还不是它") }
                    delivering += 1
                    call.order = delivering
                    switch await park(call, stops: false) {
                    case .refused where agentTurn == nil:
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
                        if agentTurn == nil { agentStarts() }
                        call.handed = true
                        owed = true
                        handed()
                    default:
                        throw BridgeError.rejected("没交出")
                    }
                }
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
        if landed, let order = call.order, let opener = call.opener, order > max(owner?.order ?? 0, asked?.order ?? 0) {
            if call.asked { asked = (order, opener, call.sawStart) } else { (owner, asked) = ((order, opener), nil) }
        }
        if call.alone, !landed, owner?.opener != nil || asked != nil, turns.facts.turnOpener != expected {
            fail("#\(call.id) 没说成，开轮者没回到会话那时的那位：该是 \(name(expected))，却是 \(name(turns.facts.turnOpener))")
        }
        if call.alone, landed, turns.facts.turnOpener != call.opener { fail("#\(call.id) 说成了，开轮者不是它") }
        if landed, call.shown != nil, !call.disturbed, call.settledMeanwhile { fail("#\(call.id) 在跑时说的一句：两轮之间多歇了一次") }
    }

    private func abort() {
        let call = begin(opener: nil, alone: false)
        for other in open { other.disturbed = true }
        trace.append("停 #\(call.id)（看到的轮 \(shown.map(String.init) ?? "无")，Agent 的轮 \(agentTurn.map(String.init) ?? "无")）")
        Task {
            do {
                try await turns.abort(stop: stop(for: call))
                if let aimed = call.shown, shown == aimed { fail("#\(call.id) 停下报成了，那一轮还显示在跑") }
                if call.shown == nil, let aimed = call.agentTurn, agentTurn == aimed { fail("#\(call.id) 停下报成了，Agent 那一轮照跑") }
            } catch {
                trace.append("  #\(call.id) 没停成：\(error)")
            }
            call.done = true
        }
    }

    private func begin(opener: TurnOpener?, alone: Bool) -> Call {
        let call = Call(id: calls.count, opener: opener, shown: shown, agentTurn: agentTurn, alone: alone)
        calls.append(call)
        justCalled = true
        return call
    }

    private func stop(for call: Call) -> @MainActor () async throws -> Void {
        { [self] in
            if let aimed = call.shown, shown != aimed { fail("#\(call.id) 的停止发给了它之后的一轮") }
            let during = shown
            if let during { stops[during, default: Stops()].inFlight += 1 }
            let verdict = await park(call, stops: true)
            if let during {
                stops[during]?.inFlight -= 1
                if verdict == .accepted { stops[during]?.accepted = true }
            }
            guard verdict == .accepted else { throw BridgeError.rejected("停不了") }
            if let turn = agentTurn {
                if call.shown == turn { halted.insert(turn) }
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
            let settledBefore = turns.facts.state.state == .settled
            let began = turns.apply(.turnStarted, at: started(turn))
            if began { turnBegan(turn, settledBefore: settledBefore) }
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
        wire = []
        let missed = shown.flatMap { $0 == agentTurn ? nil : $0 }
        let quiet = !turns.handingOver
        if let missed { failures[missed] = agentFailure }
        // 快照里在跑的是新的一轮：之前在跑的那一轮算收尾了（没交出在等的就歇下，快照不带出错），再开这一轮
        let newTurn = agentTurn.map(started).map { $0 > turns.facts.turnStartedAt ?? .distantPast } ?? false
        let settledBefore = switch turns.phase {
        case .running: !turns.handingOver
        case .idle: true
        case .handedOver: false
        }
        let began = agentTurn != nil && (turns.phase != .running || newTurn)
        turns.reconcile(runningSince: agentTurn.map(started), failure: agentTurn == nil ? agentFailure : nil)
        if began { turnBegan(agentTurns, settledBefore: settledBefore) }
        if let missed, agentTurn == nil { ended(missed, quiet: quiet) }
        sayRefusals(through: agentTurns)
        shown = agentTurn
    }

    /// 一轮开始了：同伴那一段开过轮、之后歇下了就还给会话的那位；没有话在交、也不是交出了在等它的，这一轮是 Agent 自己开的，归 `expected`。
    private func turnBegan(_ turn: Int, settledBefore: Bool) {
        for call in open where call.order != nil { call.sawStart = true }
        if let current = asked {
            if current.ran, settledBefore {
                asked = nil
                if owner == nil { owner = (0, nil) }
            } else {
                asked?.ran = true
            }
        }
        defer { owed = false }
        guard !owed, open.filter(\.says).isEmpty else { return }
        let now = turns.facts.turnOpener
        if let owner, owner.opener == nil, asked == nil {
            guard let now, !now.cue, !calls.contains(where: { $0.opener == now }) else { return fail("第 \(turn) 轮：同伴那一段歇下后会话没有那位，该给他一个新的轮号，却是 \(String(describing: now))") }
            self.owner = (owner.order, now)
            return
        }
        guard now != expected else { return }
        fail("第 \(turn) 轮是 Agent 自己开的，开轮者该是 \(name(expected))，却是 \(name(now))")
    }

    private func name(_ opener: TurnOpener?) -> String {
        calls.first { $0.opener != nil && $0.opener == opener }.map { "#\($0.id)\($0.asked ? "（同伴问的）" : "")" } ?? (opener == nil ? "空的" : "别的")
    }

    // MARK: 每步之后

    private func watchSettle() {
        guard !turns.facts.running else { return }
        for call in open { call.settledMeanwhile = true }
    }

    private var waitsOnItsTurn: (Call) -> Bool { { [shown] in $0.shown != nil && $0.shown == shown } }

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
