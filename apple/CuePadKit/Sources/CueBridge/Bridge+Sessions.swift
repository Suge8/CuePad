#if os(macOS)
import CueStore
import Darwin
import Foundation

extension Bridge {
    public func carryOver(_ before: [String: (state: WorkState, times: SessionTimes)]) { carried = before }

    public func attach(_ session: Session, via link: any SessionLink) {
        controls[session.id] = link
        var session = session
        session.waking = stillWaking(session)
        let before = slots.first { $0.id == session.id && !$0.session.upgrading }.map(\.session.carried)
            ?? (session.upgrading ? nil : carried.removeValue(forKey: session.sessionID))
        if let before, before.state.phase == session.state.phase {
            session.stateSince = before.times.stateSince
            session.busySince = before.times.busySince ?? session.busySince
        }
        guard let slot = slots.first(where: { $0.id == session.id }) else {
            session = compacting(session, after: nil)
            kept.removeAll { $0.cutOff && $0.sessionID == session.sessionID }
            kept.append(Slot(session))
            return emit(.appeared(session))
        }
        replace(slot, with: session)
    }

    /// 历史索引读到的会话名放到在线的同一会话上：各家自己起的、改的名字有的只落在文件里（Claude Code 的 `ai-title`、Grok、Codex），
    /// 这是它们到在线会话的唯一入口。名字这次变了才换（文件落后于接入报来的改名时不倒回去），在线的还没名字时补上（CuePad 重开后接回）。
    public func read(_ update: HistoryUpdate) {
        guard let name = update.history.name else { return }
        for slot in slots where slot.session.agent == update.agent && slot.sessionID == update.sessionID && (update.renamed || slot.session.name == nil) {
            self.update(slot.id) { $0.name = name }
        }
    }

    public func update(_ id: Session.ID, _ change: (inout Session) -> Void) {
        guard let slot = slots.first(where: { $0.id == id }) else { return }
        var session = slot.session
        change(&session)
        replace(slot, with: session)
    }

    private func replace(_ slot: Slot, with session: Session) {
        let previous = slot.session
        var session = compacting(session, after: previous)
        session.waking = stillWaking(session)
        guard session != previous else { return }
        slot.session = session
        if previous.state.isTurnRunning != session.state.isTurnRunning { slot.turn(running: session.state.isTurnRunning) }
        if previous.waking, !session.waking { return emit(.appeared(session)) }
        emit(session.state != previous.state || session.detail != previous.detail ? .stateChanged(session, from: previous.state) : .infoChanged(session))
    }

    public func setDraft(_ id: Session.ID, _ draft: LiveDraft?) {
        slots.first { $0.id == id }?.offer(draft)
    }

    public func show(_ event: TurnEvent, in id: Session.ID) {
        switch event {
        case .speaking(let draft): setDraft(id, draft)
        case .context(let used, let window?, let compactAt): update(id) { $0.context = ContextUsage(tokens: used, window: window, compactAt: compactAt) }
        default: break
        }
    }

    private func compacting(_ session: Session, after previous: Session?) -> Session {
        guard let paths, let compactsAt = session.agent.facts.compactsAt, var context = session.context else { return session }
        var session = session
        let before = previous?.context
        let same = before?.window == context.window && before?.tokens == context.tokens
        context.compactAt = same ? before?.compactAt : compactsAt(context.window, paths).flatMap { $0 > 0 ? $0 : nil }
        session.context = context
        return session
    }

    /// 他给这些睡着的会话选了设置，还没换上。
    public func hold(_ sessionIDs: some Sequence<String>) { waking.formUnion(sessionIDs) }

    /// 叫醒一条他睡着时选过设置的会话：`resume` 起它的进程，换上选好的（`config`）才算醒，这时才出现在 `changes()` 里。
    /// 换不成就收掉它的进程、当没醒过：它睡着时是什么样还是什么样，选好的也还在，不会有一个照旧设置活着的进程接走后面的话。
    /// 进程已经在的（上次没收掉、CuePad 重开或服务重连时自己接回来的）接着它换。
    public func wake(_ sessionID: String, as config: SessionConfig, resume: () async throws -> Session.ID) async throws -> Session.ID {
        if let live = awake(sessionID: sessionID) { return live.id }
        hold([sessionID])
        let id = if let held = session(sessionID: sessionID) { held.id } else { try await resume() }
        do { try await configure(config, in: id) } catch {
            if waking.contains(sessionID) { try? await end(id) }
            throw BridgeError.notSwitched(ShownText(error))
        }
        waking.remove(sessionID)
        update(id) { _ in }
        return id
    }

    /// 还算没醒吗。没换好就干起活来的，是别处在用它（OpenCode 自己的终端）：从此算醒了，以那边为准，选好的作废。
    private func stillWaking(_ session: Session) -> Bool {
        if session.state.hasPendingWork { waking.remove(session.sessionID) }
        return waking.contains(session.sessionID)
    }

    public func detach(_ id: Session.ID, reason: SessionEndReason) {
        controls[id] = nil
        idleTimers.removeValue(forKey: id)?.cancel()
        releasing.remove(id)
        guard let slot = slots.first(where: { $0.id == id }) else { return }
        let session = slot.session
        if reason != .reload, session.state.hasPendingWork, slot.draft != nil { slot.cutOff = true } else { kept.removeAll { $0 === slot } }
        emit(.ended(session, reason: reason))
    }

    func reviewHosted() {
        for slot in slots where !releasing.contains(slot.id) {
            let session = slot.session
            let busy = session.state.hasPendingWork
            if !session.agent.facts.releasesIdleHosted {
                continue
            } else if busy {
                idleTimers.removeValue(forKey: session.id)?.cancel()
            } else if idleTimers[session.id] == nil {
                let id = session.id, limit = hostedIdle, timing = timing
                idleTimers[id] = Task { [weak self] in
                    guard (try? await timing.sleep(limit)) != nil else { return }
                    self?.release(id)
                }
            }
        }
    }

    private func release(_ id: Session.ID) {
        guard let link = controls[id], releasing.insert(id).inserted else { return }
        idleTimers.removeValue(forKey: id)?.cancel()
        Task {
            do { try await link.end(id) } catch { releasing.remove(id) }
        }
    }
}
#endif
