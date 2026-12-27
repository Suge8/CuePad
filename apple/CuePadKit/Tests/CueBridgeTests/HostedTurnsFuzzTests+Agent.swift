#if os(macOS)
import CueStore
import Foundation
@testable import CueBridge

/// Agent 那边：它的一轮怎么开始、收尾，事件怎么报到，每步之后两边对一遍
extension TurnFuzz {
    func agentActs() {
        guard agentTurn != nil else {
            if roll(3) == 0 { agentStarts() }
            return
        }
        if reports, roll(3) == 0 { return wire.append((agentTurn!, .worked)) }
        agentFinishes(failure: roll(2) == 0 ? "出错" : nil)
    }

    /// 自己接手的那家在跑时又开始一轮，前一轮就此了结，不另报
    func agentStarts() {
        agentTurns += 1
        agentTurn = agentTurns
        wire.append((agentTurns, .started))
    }

    func agentFinishes(failure: String?) {
        let turn = agentTurn!
        agentTurn = nil
        agentFailure = failure.map { "第 \(turn) 轮\($0)" }
        if let agentFailure { wire.append((turn, .failed(agentFailure))) }
        wire.append((turn, .finished))
    }

    func sayRefusals(through turn: Int) {
        for refusal in refusals where refusal.turn <= turn {
            refusal.call.parked = false
            refusal.said.resume()
        }
        refusals.removeAll { $0.turn <= turn }
    }

    func started(_ turn: Int) -> Date { Date(timeIntervalSince1970: Double(turn)) }

    func deliverEvent() {
        let (turn, event) = wire.removeFirst()
        trace.append("事件到：第 \(turn) 轮 \(event)")
        switch event {
        case .started:
            if reports { turns.replacing { turns.apply(.turnFinished) } }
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
        case .worked:
            // 只认最晚交出的那条命令；别的话在交时先显示它的
            let before = turns.facts.turnOpener, command = calls.last { $0.says && !$0.opens && $0.order != nil }
            turns.asked()
            guard let command, command === openedBy[turn], let order = command.order, let opener = command.opener else {
                if turns.facts.turnOpener != before { fail("第 \(turn) 轮不是最晚那条命令开的，模型说了句话，开轮者却变了") }
                break
            }
            command.worked = true
            if order > owner?.order ?? 0 { owner = (order, opener) }
            for other in open { other.openerBefore = owner?.opener }
            let claiming = open.filter { $0.says && $0.opens && $0.order ?? 0 > owner?.order ?? 0 }.max { $0.order ?? 0 < $1.order ?? 0 }
            if turns.facts.turnOpener != claiming?.opener ?? owner?.opener { fail("命令 #\(command.id) 让模型干起活来，开轮者却不是它") }
        case .taken(let answer): answer(true)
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

    func reconcile() {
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

    private func watchSettle() {
        guard !turns.facts.running else { return }
        for call in open { call.settledMeanwhile = true }
    }

    func stopAwaitingStart() {
        starts += 1
        for call in open { call.awaitsStart = false }
    }

    private var waitsOnItsTurn: (Call) -> Bool { { [shown] in $0.awaitsStart || $0.shown != nil && $0.shown == shown } }

    /// 让出经主线程队列，不用 `Task.yield()`：它从主线程调要去全局线程池绕一圈，机器忙时一圈上毫秒（云端 64 个种子跑了 152 秒），
    /// 绕回来的先后也不定。所以落定只按状态认：没返回的要么停在 Agent 的答复上，要么在等它看到的那一轮收尾（钟上各有一个到停止时限的等待）。
    func quiesce() async {
        while racing || !open.allSatisfy({ $0.parked || waitsOnItsTurn($0) }) || open.filter({ !$0.parked }).count != clock.sleeperCount {
            guard ContinuousClock.now < deadline else {
                return fail("没在等 Agent 答复、等的那一轮也收尾了，却没返回：\(open.filter { !$0.parked && !waitsOnItsTurn($0) }.map(\.id))")
            }
            await withCheckedContinuation { next in DispatchQueue.main.async { next.resume() } }
        }
    }

    func check() {
        watchSettle()
        guard open.isEmpty, wire.isEmpty, !exited else { return }
        if turns.running != (agentTurn != nil) || turns.facts.running != (agentTurn != nil) || turns.handingOver {
            fail("Agent \(agentTurn == nil ? "歇着" : "在跑")，这边是 \(turns.phase)、\(turns.facts.running ? "显示在跑" : "显示歇着")")
        }
    }
}
#endif
