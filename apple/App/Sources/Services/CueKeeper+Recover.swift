#if os(macOS)
import CueAgent
import CueBridge
import CueStore
import Foundation

extension CueKeeper {

    func alarm(at now: Date) -> Date? {
        let brain: Date? = switch phase {
        case .restarting(_, _, let at): at
        case .running(let shift) where shift.turn != nil: now + (setup.timing.silence - quiet).seconds
        case .starting, .running: nil
        }
        let retry = owed.isEmpty && unfired.isEmpty && claimed ? nil : now + setup.timing.returnRetry.seconds
        return [brain, retry, detour?.nextReset(after: now)].compactMap(\.self).min()
    }

    private var quiet: Duration { setup.timing.awake() - heardAt }

    func revive(at now: Date) async {
        switch phase {
        case .restarting(let failures, _, let at) where at <= now:
            _ = await steer(attempt: true, at: now)
            await startShift(failures: failures)
        case .running(let shift) where shift.turn != nil && quiet >= setup.timing.silence:
            let minutes = Int(setup.timing.silence.seconds / 60)
            await broke(ShownText("这一轮 \(minutes) 分钟没有进展，模型可能卡住了"))
        case .starting, .running, .restarting: break
        }
    }

    func failOver(_ failure: String) async -> ShownText? {
        let summary = ErrorSummary(failure)
        guard Self.blocking(summary), let settings = brainSettings, let from = settings.runtime.known else { return nil }
        let now = self.now
        do {
            let agents = try await store.macAgents(on: setup.recorder.hostID)
            let resets = await resetsAt(agents.agent(from), kind: from, model: settings.model)
            var detour = self.detour ?? Detour(to: from)
            detour.stuck[from] = Detour.Stuck(at: now, resets: resets)
            self.detour = detour
            let home = try await store.cueProfile()?.runtime.known
            guard let (to, open) = detour.next(from: from, home: home, among: agents.brains, at: now), open, to != from else { return nil }
            use(to)
            failover = CueHealth.Failover(from: from, to: to, reason: summary.kind.words.text, at: now)
            outage = outage ?? .switched
            let why = summary.kind.words.embedded
            guard let resets else { return ShownText("\(from.name) \(why)，我已换到 \(to.name) 继续。") }
            let at = resets.formatted(Calendar.current.isDateInToday(resets) ? .dateTime.hour().minute() : .dateTime.month().day().hour().minute())
            return ShownText("\(from.name) \(why)（\(at) 重置），我已换到 \(to.name) 继续。")
        } catch {
            Self.log.error("Cue 没能换大脑：\(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// 这几类多半好了（`Recovery.hurry`）：卡着的当场重来，绕开过的那一家也重新算能用。
    func hurry(_ kinds: (Fault.Kind) -> Bool) {
        guard setbacks.contains(where: { $0.stuck && $0.failure.map { kinds(ErrorSummary($0).kind) } == true }) else { return }
        detour?.stuck = [:]
        for held in setbacks where held.stuck { edit(held.wake) { $0.due(now) } }
        input.yield(.kick)
    }

    func steer(attempt: Bool = false, at now: Date) async -> Bool {
        guard var detour else { return false }
        do {
            let lapsed = Set(detour.stuck.filter { $0.value.resets.map { $0 <= now } == true }.keys)
            if !lapsed.isEmpty {
                lapsed.forEach { detour.stuck[$0] = nil }
                self.detour = detour
            }
            let home = try await store.cueProfile()?.runtime.known
            let kinds = try await store.macAgents(on: setup.recorder.hostID).brains
            guard let (to, open) = detour.next(from: detour.to, home: home, among: kinds, at: now) else { return false }
            if open, to != detour.to || lapsed.contains(to) { for held in setbacks where held.stuck { edit(held.wake) { $0.due(now) } } }
            guard to != detour.to, open || attempt else { return false }
            use(to)
            return true
        } catch {
            Self.log.error("Cue 没能换大脑：\(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func use(_ kind: AgentKind) {
        detour?.to = kind
        Self.log.notice("Cue 换大脑到 \(kind.rawValue, privacy: .public)")
    }

    func markDown() {
        guard let kind = brainSettings?.runtime.known, var detour else { return }
        detour.stuck[kind] = Detour.Stuck(at: now, resets: detour.stuck[kind]?.resets)
        self.detour = detour
    }

    private func resetsAt(_ agent: MacAgent?, kind: AgentKind, model: String?) async -> Date? {
        guard let agent,
              let option = model.flatMap(kind.modelKey).flatMap({ key in agent.models.first { $0.key == key } }) ?? agent.defaultModel,
              let quotas = try? await store.accountQuotas(on: setup.recorder.hostID),
              let quota = option.quota(in: quotas)
        else { return nil }
        let now = self.now
        return quota.binding(at: now, model: option.key.id).map(\.resetsAt).flatMap { $0 > now ? $0 : nil }
    }


    /// 这个模型在这家用不了（起大脑时这家明说不认，或回合里提供方明说不存在、用不了）：设置改回上一个确实跑成过一轮的模型
    /// （`Progress.worked`；没有、或用不了的正是它，就用这一家的默认），返回要对他说的“没换成哪个、改回哪个”。
    /// 用不了的正是上回跑成过的（先前改回的那个，或他一直用着、后来下架的）时，他这次没有选它，说“它现在用不了、改用默认”。
    /// 设置已被他改走、或绕行到了别家时不动，返回 nil（按大脑出了问题处理）。没有明确信号的失败不走这里，不动他的设置。
    func revertUnusable(_ failing: BrainSettings, why: String) async -> ShownText? {
        guard let model = failing.model else { return nil }
        let worked = progress.worked?[failing.runtime.rawValue]
        let back = worked == model ? nil : worked
        do {
            let after = try await store.updateCueProfile { profile in
                guard profile.runtime == failing.runtime, profile.model == model else { return }
                profile.model = back
            }
            guard after.runtime == failing.runtime, after.model == back else { return nil }
        } catch {
            Self.log.error("Cue 的设置没能改回能用的模型：\(error.localizedDescription, privacy: .public)")
            return nil
        }
        Self.log.notice("Cue 的模型 \(model, privacy: .public) 用不了，改回 \(back ?? "默认", privacy: .public)")
        if worked == model { return ShownText("\(model) 暂时不可用：\(why)\n已改用默认模型。") }
        return back.map { ShownText("更换 \(model) 失败：\(why)\n已改回 \($0)。") } ?? ShownText("更换 \(model) 失败：\(why)\n已改回默认模型。")
    }

    func tellDown(_ reason: ShownText) async {
        guard outage != .down else { return }
        outage = .down
        await say(.cue, ShownText("我启动失败了：\(reason.embedded)\n我会自动重试；给我发条消息，我会马上重试。"), urgent: true)
    }

    func recovered(_ resolved: Bool) async {
        let kind = brainSettings?.runtime.known
        if let detour, let kind {
            do {
                let home = try await store.cueProfile()?.runtime.known
                self.detour = kind == home ? nil : Detour(to: kind, stuck: detour.stuck.filter { $0.key == home })
            } catch {
                Self.log.error("Cue 读设置失败，绕行照旧：\(error.localizedDescription, privacy: .public)")
            }
        }
        guard resolved else { return }
        toldFailure = nil
        guard outage != nil, let kind else { return }
        outage = nil
        await say(.cue, ShownText("已恢复工作，使用 \(kind.name)。"))
    }


    var health: CueHealth {
        var health = CueHealth(phase: .starting, runtime: brainSettings?.runtime.known, model: brainSettings?.model, lastFailure: trouble, failover: failover)
        switch phase {
        case .starting(let failures): health.failures = failures
        case .running(let shift):
            (health.phase, health.shiftStartedAt, health.failures) = (.running, shift.startedAt, shift.failures)
        case .restarting(let failures, _, let at):
            (health.phase, health.failures, health.nextRetry) = (.restarting, failures, at)
        }
        return health
    }

    func writeHealth() {
        let health = health
        guard health != writtenHealth else { return }
        do {
            try health.write(library: setup.library)
            writtenHealth = health
        } catch {
            Self.log.error("Cue 的健康没能写下：\(error.localizedDescription, privacy: .public)")
        }
    }

    func clearHealth() {
        guard writtenHealth != nil else { return }
        do {
            try FileManager.default.removeItem(at: CueHealth.file(in: setup.library))
        } catch {
            Self.log.error("Cue 的健康文件没能删掉：\(error.localizedDescription, privacy: .public)")
        }
        writtenHealth = nil
    }
}
#endif
