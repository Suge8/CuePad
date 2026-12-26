#if os(macOS)
import CueBridge
import CueStore

extension MacExecutor {
    /// 会话正做着的任务改了内容：等它做完手上这一步提醒一次，它自己去读。没交到的（这家不能中途收，或这一轮刚好结束）还欠着，
    /// 不为它叫醒会话，随下一句对它说的话带去（`send`）。
    func followTaskChanges() async throws {
        var known: [String: [String]] = [:]
        for try await tasks in store.observe({ [hostID] in try $0.tasksInHand(on: hostID) }) {
            for (session, versions) in tasks where known[session] != versions { try await remind(session) }
            known = tasks
        }
    }

    private func remind(_ ref: String) async throws {
        guard let session = bridge.session(sessionID: ref) else { return }
        let changed = try await store.claimTaskChange(of: ref)
        guard !changed.cards.isEmpty else { return }
        do {
            try await bridge.remind(brief.changed(changed.cards), in: session.id)
        } catch {
            AppServices.log.notice("任务改了，没能中途提醒 \(session.agent.rawValue, privacy: .public)，随下一句带去：\(String(describing: error), privacy: .public)")
            try await store.returnTaskChange(changed)
        }
    }
}
#endif
