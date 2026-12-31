#if os(macOS)
import CueAgent
import CueBridge
import CueStore
import CueText
import Foundation

extension CueKeeper {
    var shift: Shift? {
        if case .running(let shift) = phase { shift } else { nil }
    }

    var turn: Turn? { shift?.turn }

    func updateShift(_ edit: (inout Shift) -> Void) {
        guard case .running(var shift) = phase else { return }
        edit(&shift)
        phase = .running(shift)
    }

    func startShift(failures: Int = 0) async {
        phase = .starting(failures: failures)
        do {
            let profile = try await store.cueProfile() ?? CueProfile()
            let settings = BrainSettings(profile, detour)
            brainSettings = settings
            guard let runtime = settings.runtime.known, let launch = try await setup.launch(runtime) else {
                return await broke(ShownText("这台 Mac 上没有找到 \(settings.runtime.rawValue)"))
            }
            let brain = try await setup.brain(
                runtime, launch, model: settings.model, effort: settings.effort, fast: settings.fast,
                systemPrompt: CuePrompt.system(name: profile.name, agents: launch.agents, runtime: runtime, interface: .current),
                tools: ["--wait", "\(setup.timing.sayWait)"]).startBrain()
            shifts += 1
            let id = shifts, input = input
            phase = .running(Shift(id: id, brain: brain, startedAt: now, failures: failures))
            Task { for await event in brain.events { input.yield(.brain(id, event)) } }
            Self.log.notice("Cue 第 \(id) 个班次开始（\(runtime.rawValue, privacy: .public)）")
        } catch HostedSessionError.modelUnusable(let why) {
            guard let settings = brainSettings, let reverted = await revertUnusable(settings, why: why) else { return await broke(ShownText.verbatim(why)) }
            await say(.cue, reverted)
            await startShift(failures: failures)
        } catch {
            await broke(ShownText(error))
        }
    }

    func broke(_ reason: ShownText) async {
        Self.log.error("Cue 的大脑出了问题：\(reason.text, privacy: .public)")
        trouble = CueHealth.Failure(at: now, text: reason.text)
        let failures: Int
        switch phase {
        case .starting(let before): failures = before + 1
        case .running(let shift):
            if let turn = shift.turn {
                var round = turn.round
                round.failure = round.failure ?? reason.text
                close(round)
                retrying = round.failure
                if let woke = turn.selfStarted, !Setback.supersedable(woke) { setBack(reason.text, told: turn.told, retrying: woke) }
            }
            await retire(shift)
            speech.offer(nil)
            failures = shift.failures + 1
        case .restarting: return
        }
        if let switched = await failOver(reason.text) {
            phase = .restarting(failures: 0, reason: reason, at: now)
            return await say(.cue, switched)
        }
        phase = .restarting(failures: failures, reason: reason, at: now + setup.timing.restartDelay(after: failures).seconds)
        guard setup.timing.isDown(after: failures) else { return }
        markDown()
        await tellDown(reason)
    }

    func retire(_ shift: Shift) async {
        await shift.brain.stop()()
        updateShift { shift in
            (shift.handed, shift.taken) = ([:], [])
            shift.turn?.delivered = []
        }
        owed.formUnion(shift.unanswered)
    }

    func handle(_ event: TurnEvent) async {
        switch event {
        case .speaking, .context: break
        default: Self.log.info("Cue 的大脑：\(String(describing: event).prefix(200), privacy: .private)")
        }
        heardAt = setup.timing.awake()
        switch event {
        case .turnStarted:
            speech.offer(nil)
            if turn == nil {
                let round = beginRound(.message, sent: [], at: now)
                updateShift {
                    $0.turn = Turn(answersYou: true, round: round, delivered: $0.taken, told: marks)
                    $0.taken = []
                }
            }
        case .received(let id):
            guard let ids = shift?.handed[id] else { return }
            do { try await store.markCueMessagesDelivered(ids) } catch { return await broke(ShownText(error)) }
            updateShift { shift in
                shift.handed[id] = nil
                guard shift.turn != nil else { return shift.taken += ids }
                shift.turn?.answersYou = true
                shift.turn?.delivered += ids
            }
        case .speaking(let draft):
            updateShift { $0.turn?.speaking = draft }
            speech.offer(turn?.answersYou == true ? draft : nil)
        case .context(let used, _, _):
            updateShift {
                $0.context = CueContext(used: used)
                $0.lastRequest = now
            }
        case .tool(let id, let name, let arguments): await began(id, name, arguments)
        case .toolDone(let id, let result, let failed): await ended(id, result: result, failed: failed)
        case .failed(let raw):
            updateShift { $0.turn?.round.failure = raw }
            trouble = CueHealth.Failure(at: now, text: raw)
            let summary = ErrorSummary(raw)
            if let settings = brainSettings, let model = settings.model, summary.refuses(model: model),
               let reverted = await revertUnusable(settings, why: summary.message ?? raw) {
                updateShift { $0.turn?.replay = true }
                if let turn, turn.answersYou { await reply(reverted, in: turn) } else { await say(.cue, reverted) }
                return
            }
            if let switched = await failOver(raw) {
                updateShift {
                    $0.retiring = true
                    $0.turn?.replay = true
                }
                if let turn, turn.answersYou { await reply(switched, in: turn) } else { await say(.cue, switched) }
                return
            }
            if let woke = turn?.selfStarted, firstError(woke), !Self.blocking(summary) { return }
            if let turn, !Self.retriesLater(turn, after: raw) { return }
            guard !stuck, summary.message != toldFailure else { return }
            toldFailure = summary.message
            if Self.blocking(summary) { outage = .down }
            if let turn, turn.answersYou { await reply(Self.failed(raw), in: turn) } else { await say(.cue, Self.failed(raw)) }
        case .turnFinished:
            await leaveUnattended()
            guard var finished = turn else { return }
            let reply = finished.writesReply ? finished.speaking?.text : nil
            let said = reply?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            // 没说话时，收下的每句话都要有一次在它之后、成功、他看得到的调用（`CueTools.shows`）才算答了
            let shown = Set(finished.round.calls.filter { !$0.failed && CueTools.shows(tool: $0.name, arguments: $0.arguments) }.flatMap(\.requests))
            if finished.round.failure == nil, !said, !finished.delivered.allSatisfy(shown.contains) { finished.round.failure = Self.noAnswer }
            let later = finished.round.failure.map { Self.retriesLater(finished, after: $0) } ?? false
            if let failure = finished.round.failure, !later,
               !finished.delivered.isEmpty || !stuck && ErrorSummary(failure).message != toldFailure {
                toldFailure = ErrorSummary(failure).message
                await self.reply(Self.failed(failure), in: finished)
            }
            do {
                finished.round.row = try await finish(finished, reply: reply, answered: !later)
            } catch {
                Self.log.error("Cue 这一轮的收尾没能写进资料库：\(error.localizedDescription, privacy: .public)")
                owed.formUnion(finished.delivered)
            }
            close(finished.round)
            updateShift {
                $0.turn = nil
                $0.failures = 0
            }
            if let failure = finished.round.failure {
                if finished.replay {
                    await replay(finished, failure: failure)
                } else if later {
                    if let woke = finished.selfStarted { setBack(failure, told: finished.told, retrying: woke, stops: finished.stops) }
                    if !finished.delivered.isEmpty { setBack(failure, told: finished.told, retrying: .message, holding: finished.delivered) }
                    owed.formUnion(finished.delivered)
                }
            } else {
                setbacks = setbacks.filter { $0.wake != finished.round.wake && ($0.stuck || !$0.supersedable) }.map { held in
                    var held = held
                    held.hurry(now, with: brainSettings)
                    return held
                }
                if case .schedule(let fires) = finished.selfStarted {
                    unfired += fires
                    await recordFires()
                }
                if finished.selfStarted == .enabled, let greeting {
                    progress.greeted = greeting
                    save()
                }
                await recovered(!stuck)
                if let settings = brainSettings {
                    var worked = progress.worked ?? [:]
                    worked[settings.runtime.rawValue] = settings.model
                    progress.worked = worked
                }
                await markTold(finished)
                progress.marks = finished.told
                save()
            }
        case .exited(let reason):
            await broke(reason.map { ShownText("模型意外退出（\($0.embedded)）") } ?? ShownText("模型意外退出"))
        case .saidElsewhere:
            break
        }
    }

    /// 出错的一轮里收下的话怎么落：退回、稍后重来（换了大脑重放、自己醒来的、额度登录这类卡住的错）为真；
    /// 否则就此答复——出错的话就是答复，在收尾时连同这一轮最终收下的话一起写，收下了话就不因同一个错说过而省掉
    /// （省掉了这些话就没有答复，也不会再试）；一句没收下的照旧去重。
    static func retriesLater(_ turn: Turn, after failure: String) -> Bool {
        turn.replay || turn.selfStarted != nil || blocking(ErrorSummary(failure))
    }

    /// 收下了他的话、却既没说话也没调工具就收尾：算这一轮出错（调了工具没说话的是用做事答了；没收下他的话的醒来什么都不说是正常的）
    static let noAnswer = ShownText("没有给出回答").embedded

    static func failed(_ raw: String) -> ShownText {
        let summary = ErrorSummary(raw)
        return switch summary.kind {
        case .login: ShownText("我的登录过期了，登录好就接着回你")
        case .quota: ShownText("我的额度用完了，恢复后就接着回你")
        case .other: ShownText("这一轮出错了：\(summary.message ?? raw)")
        default: ShownText("这一轮出错了：\(summary.kind.words.embedded)")
        }
    }

    func began(_ id: String, _ name: String, _ arguments: String) async {
        let named = await CueActivity.named(tool: name, arguments: arguments, store: store)
        let step = CueActivity.step(tool: name, arguments: arguments, named: named)
        updateShift { $0.turn?.round.calls.append(CueToolCall(
            id: id, name: name, arguments: arguments, named: named, step: step,
            detail: step == nil ? CueActivity.detail(tool: name, arguments: arguments) : nil, startedAt: now, requests: turn?.delivered ?? [])) }
        await recordRound()
    }

    func ended(_ id: String, result: String, failed: Bool) async {
        guard let call = turn?.round.calls.last(where: { $0.id == id && $0.finishedAt == nil }) else { return }
        if failed, CueToolsDown.matches(result) {
            Self.log.error("Cue 的工具服务没了：这一轮做完换个班次")
            updateShift { $0.retiring = true }
        }
        var item = await CueActivity.item(tool: call.name, arguments: call.arguments, named: call.named, failed: failed, store: store)
        if !failed, let receipt = CueToolReceipt(result: result) {
            switch receipt.kind {
            case .request where call.name == "task" && [.start, .talk, .add].contains(item.kind):
                item.cueRequests = call.requests.isEmpty ? nil : call.requests
                item.deliveries = [receipt.id]
            case .reply where ["task", "tell"].contains(call.name):
                do { try await store.associateCueReply(receipt.id, answering: call.requests) }
                catch { Self.log.error("Cue 回复的来源没能写进资料库：\(error.localizedDescription, privacy: .public)") }
            default: break
            }
        }
        updateShift { $0.turn?.round.finish(id, result: result, failed: failed, item: item) }
        await recordRound()
    }

    func recordRound() async {
        guard let turn, !turn.round.calls.isEmpty else { return }
        do {
            let row = try await store.recordCueRound(
                turn.round.row, startedAt: turn.round.startedAt, answersYou: turn.answersYou, tools: turn.round.process, wake: turn.selfStarted)
            updateShift { $0.turn?.round.row = row }
        } catch {
            Self.log.error("Cue 这一轮的经过没能写进资料库：\(error.localizedDescription, privacy: .public)")
        }
    }

    func finish(_ turn: Turn, reply: String?, answered: Bool) async throws -> UUID? {
        try await setup.recorder.finishCueRound(
            turn.round.row, startedAt: turn.round.startedAt, answersYou: turn.answersYou, tools: turn.round.calls.isEmpty ? nil : turn.round.process,
            reply: reply, as: turn.author, context: shift?.context, answeredRequests: answered ? turn.delivered : [])
    }

    private func markTold(_ turn: Turn) async {
        let failed = turn.round.calls.filter(\.failed).compactMap { call -> UUID? in
            guard let receipt = CueToolReceipt(result: call.result ?? ""), receipt.kind == .request else { return nil }
            return receipt.id
        }
        do {
            try await store.markCueTold(failed)
            try await store.hear(turn.heard, his: turn.answersYou)
        } catch {
            Self.log.error("Cue 记下已知道的变化没写成，下一轮会再报一次：\(error.localizedDescription, privacy: .public)")
        }
    }

    func changes(at now: Date) async throws -> [CueChange] {
        try await store.cueChanges(after: marks, at: now).changes
    }

    private func setBack(_ failure: String, told: CueMarks, retrying wake: CueWake, now: Bool = false, holding: [UUID] = [], stops: [CueStop] = []) {
        let at = self.now
        let stalls = setbacks.first { $0.wake == wake }?.stalls ?? 0
        let stage: Setback.Stage =
            if stuck || Self.blocking(ErrorSummary(failure)) {
                now ? .slow(at: at, stalls: stalls, stuck: true) : .slow(at: at + setup.timing.slowDelay(after: stalls + 1).seconds, stalls: stalls + 1, stuck: true)
            } else if now {
                .again(at: at)
            } else if firstError(wake) {
                .again(at: at + setup.timing.retryWake.seconds)
            } else if !Setback.supersedable(wake) {
                .slow(at: at + setup.timing.slowDelay(after: stalls + 1).seconds, stalls: stalls + 1, stuck: false)
            } else {
                .awaitingChange
            }
        var held = Setback(stage: stage, wake: wake, told: told, failure: failure, held: Set(holding), stops: stops)
        guard let existing = setbacks.firstIndex(where: { $0.wake == wake }) else { return setbacks.append(held) }
        held.hurried = setbacks[existing].hurried
        setbacks[existing] = held
    }

    private func replay(_ turn: Turn, failure: String) async {
        retrying = failure
        if let woke = turn.selfStarted { setBack(failure, told: turn.told, retrying: woke, now: true) }
        owed.formUnion(turn.delivered)
    }
}

extension CueKeeper.Setup {
    /// 在这台 Mac 上起 `runtime` 要的一切；`tools` 是 CuePad 工具服务的参数，不给就一样工具都没有。
    func brain(
        _ runtime: AgentKind, _ launch: CueLaunch, model: String?, effort: ThinkingLevel?, fast: Bool = false, systemPrompt: String, tools: [String]?
    ) async throws -> CueBrainConfig {
        try await runtimes[runtime]?.prepareForBrain()
        let work = directory.appending(path: "work", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        return CueBrainConfig(
            runtime: runtime, executable: launch.executable, model: model, effort: effort, fast: fast, systemPrompt: systemPrompt, workingDirectory: work,
            mcp: tools.map { [helper.path, "mcp"] + $0 } ?? [],
            environment: [
                LibraryLocation.environmentKey: library.path, CueStore.hostEnvironmentKey: recorder.hostID,
                AgentKind.pi.facts.homeVariable: piAgentDirectory.path, "PATH": launch.path,
            ],
            timing: recorder.store.timing)
    }
}
#endif
