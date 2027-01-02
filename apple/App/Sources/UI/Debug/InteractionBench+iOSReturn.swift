#if os(iOS) && DEBUG
import CueStore
import QuartzCore
import UIKit

/// `IOSInteractionBench` 里离开再回来的那几项，停在 Cue 页、会话页、进展页各量：「回前台·页」不在时什么都没来，「回前台带新·页」回来的那一刻落进一批别的设备写的（`arrive`）。
/// App 写 `AWAIT 名 away 秒`，`perf.py` 把设置切到前台、过这么多秒再切回来。
/// - 点击回合、其中的指令：从 `willEnterForeground` 那一圈起，到 `didBecomeActive` 那一圈完。合计、最重一圈、主线程指令：到变活跃后一秒。
/// - `awayM`：离开后到回来前主线程的指令（百万）；`awayMB`：回来前那一刻的占用。
extension IOSInteractionBench {
    static let returnSteps = ["回前台·Cue", "回前台·会话", "回前台·进展", "回前台带新·Cue", "回前台带新·会话", "回前台带新·进展"]

    static func returns(_ workspace: Workspace, session: UUID, wants: (String) -> Bool, write: @escaping (String) -> Void, row: ([String: Any]) -> Void) async {
        let store = workspace.services.store
        let places: [(String, () -> Void)] = [
            ("Cue", { workspace.select(.cue) }),
            ("会话", { workspace.select(.cue); workspace.openSession(session) }),
            ("进展", { workspace.select(.progress) }),
        ]
        for (place, go) in places {
            for (name, brings) in [("回前台·\(place)", false), ("回前台带新·\(place)", true)] where wants(name) {
                workspace.path.removeAll()
                go()
                for round in 1...3 {
                    await viewTypesReady()
                    await Task.wait(for: .seconds(2))
                    var measured = await Self.awayAndBack(name, write: write) { if brings { await arrive(round, open: session, store: store) } }
                    (measured["name"], measured["landed"]) = (name, Self.landed(workspace))
                    row(measured)
                }
            }
        }
    }

    private static func awayAndBack(_ name: String, write: (String) -> Void, landing: @escaping @MainActor () async -> Void) async -> [String: Any] {
        let recorder = FrameRecorder()
        var back = 0, active = 0, instructions = 0.0, awayMB = 0.0
        turns.begin(CACurrentMediaTime(), root: nil)
        let (actives, became) = AsyncStream<Void>.makeStream()
        func on(_ name: Notification.Name, _ body: @escaping @MainActor () -> Void) -> any NSObjectProtocol {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in MainActor.assumeIsolated(body) }
        }
        let observers = [
            on(UIApplication.willEnterForegroundNotification) {
                (back, instructions, awayMB) = (turns.turn, instructionsMillions(), footprintMB())
                recorder.start()
            },
            on(UIApplication.didBecomeActiveNotification) {
                active = turns.turn
                became.yield()
            },
        ]
        write("AWAIT \(name) away 6")
        for await _ in actives { break }
        observers.forEach(NotificationCenter.default.removeObserver)
        Task { await landing() }
        await Task.wait(for: .seconds(1))
        let log = turns.finish().log
        var row = TurnLog.metrics((Array(log[back...]), active - back, log[back].at), instructions: instructions, frames: recorder.stop())
        row["awayM"] = (Double(log[..<back].reduce(0) { $0 + $1.instructions }) / 100_000).rounded() / 10
        row["awayMB"] = awayMB
        row["footprintMB"] = footprintMB()
        return row
    }

    /// 一次拉取落下的一批：开着的那条会话又答了一段，另外三条停下或又跑起来，Cue 说了一句。
    private static func arrive(_ round: Int, open: UUID, store: CueStore) async {
        await DebugScene.running("回来时落进一批") {
            let items = try await store.sessionPage(SessionQuery(limit: 40)).items.filter { $0.state.state != .known(.ended) }
            let open = items.first { $0.state.id == open }
            for item in [open].compactMap(\.self) + items.filter({ $0.state.id != open?.state.id }).prefix(3) {
                let session = item.state, seq = Int64(Date.now.timeIntervalSince1970 * 1000)
                try await store.writeTranscript(SessionTranscript(
                    sessionID: session.sessionID,
                    messages: [
                        ChatMessage(sessionID: session.sessionID, entryID: "back-\(seq)", seq: seq, role: .user, text: "再看一遍第 \(round) 处", at: .now),
                        ChatMessage(sessionID: session.sessionID, entryID: "back-\(seq + 1)", seq: seq + 1, role: .pi, text: "第 \(round) 处看过了。\n\n- 顺序没变\n- 断言改成按首次加入时间排\n\n```ts\nqueue.sort((a, b) => a.firstJoinedAt - b.firstJoinedAt)\n```", at: .now),
                    ], recap: Recap(lastPrompt: "再看一遍第 \(round) 处", lastReply: "第 \(round) 处看过了。")))
                _ = try await DebugScene.demoRecorder(store, host: session.hostID).update(
                    sessionID: session.sessionID, state: round % 2 == 0 ? .settled : .thinking, title: session.title, directory: session.folder, projectID: session.projectID, agent: session.agent.known)
            }
            _ = try await store.addCueMessage(.cue, text: "第 \(round) 处看过了，没有要你定的。")
        }
    }
}
#endif
