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
final class TurnFuzz {
    /// `worked`：模型说了话或动了手；`taken`：自己接手的那家回说开始办这一句了（连接断了是 false）
    enum Wire { case started, worked, failed(String), finished, taken((Bool) -> Void) }
    enum Verdict { case accepted, rejected, handed, dropped, refused }

    final class Call {
        let id: Int
        let opener: TurnOpener?
        /// 说的话；false 是 Agent 自己办完的斜杠命令：它那一轮活是它的，从不算它开的
        let opens: Bool
        let shown: Int?
        let agentTurn: Int?
        var openerBefore: TurnOpener?
        var alone: Bool
        var parked = false
        var handed = false
        var disturbed = false
        var settledMeanwhile = false
        /// 交出了、在等它那一轮报来开始才返回（`HostedTurns.send` 不带 `handed` 的那种）
        var awaitsStart = false
        /// 命令那一轮里模型干起了活：从此算它开的
        var worked = false
        var done = false
        /// 第几个开始交出的（停完上一轮、进到交出这一步的先后）
        var order: Int?

        init(id: Int, opener: TurnOpener?, opens: Bool, shown: Int?, agentTurn: Int?, openerBefore: TurnOpener?, alone: Bool) {
            (self.id, self.opener, self.opens, self.shown, self.agentTurn, self.openerBefore, self.alone) = (id, opener, opens, shown, agentTurn, openerBefore, alone)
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

    let clock = ManualTiming()
    let turns: HostedTurns
    /// 这一家自己接手、自己报每一轮（`ACPTurnReporter`）：说一句不先停，按交出的先后一句句收，它报来新的一轮就是换了；停下也不经 `HostedTurns`
    let reports: Bool
    /// 哪一句开的这一轮；并进 Agent 自己那一轮的不在里面
    var openedBy: [Int: Call] = [:]
    private var rng: UInt64
    var agentTurn: Int?
    var agentTurns = 0
    var agentFailure: String?
    var wire: [(turn: Int, event: Wire)] = []
    var shown: Int?
    var failures: [Int: String] = [:]
    var stops: [Int: Stops] = [:]
    var halted: Set<Int> = []
    var calls: [Call] = []
    private var gates: [Gate] = []
    var refusals: [(turn: Int, call: Call, said: CheckedContinuation<Void, Never>)] = []
    private var justCalled = false
    /// 会话此刻是谁的：说成了的话里开始交出最晚的那句（这边自己记，不读被测的）；没有话在交时开始的一轮归它
    var owner: (order: Int, opener: TurnOpener)?
    private var delivering = 0
    /// 交出了一句、它的那一轮还没开始：下一次开始是它的
    var owed = false
    /// 等开始的几回等到头：报来了开始，或不会来了（停下、断线后重连、进程没了）
    var starts = 0
    var racing = false
    let deadline: ContinuousClock.Instant
    var exited = false
    var trace: [String] = []
    private(set) var broken: String?

    init(seed: UInt64, stuckAfter deadline: ContinuousClock.Instant) {
        rng = seed
        reports = seed % 3 == 0
        self.deadline = deadline
        turns = HostedTurns(timing: clock.timing)
    }

    func roll(_ n: Int) -> Int {
        rng &+= 0x9E37_79B9_7F4A_7C15
        var z = rng
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Int((z ^ (z >> 31)) % UInt64(n))
    }

    func fail(_ what: String) {
        if broken == nil { broken = what }
    }

    var open: [Call] { calls.filter { !$0.done } }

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
            let lost = wire
            (agentTurn, wire, shown) = (nil, [], nil)
            for case (_, .taken(let answer)) in lost { answer(false) }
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
        var moves: [(weight: Int, move: () -> Void)] = [(3, agentActs)]
        if !reports { moves.append((1, reconcile)) }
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
        let deliver: @MainActor (@escaping @MainActor () -> Void) async throws -> Void = { [self] handed in
            if (opens ? turns.facts.turnOpener : turns.facts.command) != opener { fail("#\(call.id) 开始交出时活还不是它的") }
            delivering += 1
            call.order = delivering
            let before = starts, verdict = await park(call, stops: false)
            if reports {
                guard verdict == .handed else { throw BridgeError.refused("没登录") }
                agentStarts()
                openedBy[agentTurns] = call
                owed = true
                call.parked = true
                call.handed = await withCheckedContinuation { next in
                    wire.append((agentTurns, .taken { taken in
                        if taken { handed() }
                        call.parked = false
                        next.resume(returning: taken)
                    }))
                }
                if !call.handed { throw BridgeError.sessionEnded }
                return
            }
            switch verdict {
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
                if agentTurn == nil {
                    agentStarts()
                    openedBy[agentTurns] = call
                }
                call.handed = true
                owed = true
                handed()
                call.awaitsStart = waits && !turns.running && starts == before
            default:
                throw BridgeError.rejected("没交出")
            }
        }
        Task {
            do {
                if reports { try await turns.send(opener: opener, opens: opens, stop: nil, deliver: deliver) }
                else if waits { try await turns.send(opener: opener, opens: opens, stop: stop(for: call)) { try await deliver {} } }
                else { try await turns.send(opener: opener, opens: opens, stop: stop(for: call), deliver: deliver) }
                if call.awaitsStart { fail("#\(call.id) 它那一轮还没报来开始就返回了") }
                said(call, refused: false)
            } catch {
                said(call, refused: error as? BridgeError == .refused("没登录"))
                trace.append("  #\(call.id) 没说成：\(error)")
            }
            call.done = true
        }
    }

    func said(_ call: Call, refused: Bool) {
        let landed = call.handed && !refused
        if landed, call.opens, let order = call.order, let opener = call.opener, order > owner?.order ?? 0 { owner = (order, opener) }
        if call.alone, !landed || !call.opens && !call.worked, turns.facts.turnOpener != call.openerBefore { fail("#\(call.id) \(landed ? "是条命令" : "没说成")，开轮者却不是原来的") }
        if call.alone, landed, call.opens, turns.facts.turnOpener != call.opener { fail("#\(call.id) 说成了，开轮者不是它") }
        if !call.opens, !landed || turns.phase == .idle, turns.facts.command == call.opener { fail("命令 #\(call.id) \(landed ? "已经没有一轮在跑" : "没说成")，却还算在办") }
        if landed, call.shown != nil, !call.disturbed, call.settledMeanwhile { fail("#\(call.id) 在跑时说的一句：两轮之间多歇了一次") }
    }

    private func abort() {
        guard !reports else {
            trace.append("停（Agent 的轮 \(agentTurn.map(String.init) ?? "无")）")
            for other in open { other.disturbed = true }
            if agentTurn != nil { agentFinishes(failure: nil) }
            return
        }
        let call = begin(opener: nil, opens: false, alone: false)
        for other in open { other.disturbed = true }
        stopAwaitingStart()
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

    private func begin(opener: TurnOpener?, opens: Bool, alone: Bool) -> Call {
        let call = Call(id: calls.count, opener: opener, opens: opens, shown: shown, agentTurn: agentTurn, openerBefore: turns.facts.turnOpener, alone: alone)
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
        let index = reports ? 0 : roll(gates.count)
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
}
#endif
