#if os(macOS)
import CueAgent
import CueStore
import Foundation

extension CueKeeper {
    /// 卡住时欠着的停当场留给他；会话叫醒的那一轮头一回没成的先等它重来（`Setback.retriesStops`）。
    func leaveStops(_ changes: [CueChange]) async throws {
        guard !setbacks.contains(where: \.retriesStops) else { return }
        for stop in changes.compactMap(\.stop) { _ = try await store.leaveUnattended(stop) }
    }

    /// 会话叫醒的一轮做完，它看过的停还欠着的留给他；没成的一轮只留上回也没成的。没能留下的算这一轮出错，照出错重来：它还欠着。
    func leaveUnattended() async {
        guard let turn else { return }
        do {
            for stop in turn.round.failure == nil ? turn.stops : failedBefore(turn).filter(turn.stops.contains) {
                guard let session = try await store.leaveUnattended(stop) else { continue }
                let arguments = String(decoding: try JSONSerialization.data(withJSONObject: ["action": "leave", "session": session.sessionID]), as: UTF8.self)
                let id = "unattended-\(session.sessionID)"
                await began(id, "task", arguments)
                await ended(id, result: "这一轮没给它去处，CuePad 已替你把它留给他回。", failed: false)
            }
        } catch {
            Self.log.error("没给去处的停下没能留给他回：\(error.localizedDescription, privacy: .public)")
            let failure = turn.round.failure ?? ShownText(error).text
            updateShift { $0.turn?.round.failure = failure }
        }
    }

    private func failedBefore(_ turn: Turn) -> [CueStop] {
        guard let woke = turn.selfStarted, Setback.supersedable(woke) else { return [] }
        return setbacks.first { $0.wake == woke }?.stops ?? []
    }
}
#endif
