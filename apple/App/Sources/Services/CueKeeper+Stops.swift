#if os(macOS)
import CueAgent
import CueStore
import Foundation

extension CueKeeper {
    /// 卡在他的话或定时上：重试的只是那一件，卡住之后停下的会话当场留给他。卡在会话动静上的不留，重试会处理。
    func leaveStops(at now: Date) async throws {
        let held = setbacks.filter(\.stuck)
        guard held.allSatisfy({ !$0.supersedable }), let since = held.map(\.since).min() else { return }
        for change in try await changes(at: now) {
            guard let session = change.session, session.state.known?.isStopped == true, session.stateSince > since else { continue }
            // 做完的那件只是正常歇下：随后休眠，留给他会重开它
            if change.kind == .settled, !change.interrupted, (change.leaf ?? change.task)?.status == .done { continue }
            _ = try await store.leaveUnattended(CueLeft(stopOf: session), given: [])
        }
    }

    func leaveUnattended() async {
        guard let turn else { return }
        let stops = turn.round.failure == nil ? turn.stops : failedBefore(turn).filter(turn.stops.contains)
        guard !stops.isEmpty else { return }
        let given = Set(turn.round.calls.filter { !$0.failed && CueActivity.settlesStop(tool: $0.name, arguments: $0.arguments) }
            .flatMap { [$0.named.task, $0.named.session] }.compactMap(\.self))
        for stop in stops {
            do {
                guard let session = try await store.leaveUnattended(stop, given: given) else { continue }
                let arguments = String(decoding: try JSONSerialization.data(withJSONObject: ["action": "leave", "session": session.sessionID]), as: UTF8.self)
                let id = "unattended-\(session.sessionID)"
                await began(id, "task", arguments)
                await ended(id, result: "这一轮没给它去处，CuePad 已替你把它留给他回。", failed: false)
            } catch {
                Self.log.error("没给去处的停下没能留给他回：\(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func failedBefore(_ turn: Turn) -> [CueLeft] {
        guard let woke = turn.selfStarted, Setback.supersedable(woke) else { return [] }
        return setbacks.first { $0.wake == woke }?.stops ?? []
    }
}
#endif
