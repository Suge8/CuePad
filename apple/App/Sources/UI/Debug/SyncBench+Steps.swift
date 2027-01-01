#if DEBUG && os(macOS)
import CueStore
import Foundation

extension SyncBench {
    /// 在跑的长任务（`sync-bench.py steps`）：一轮已经做了很多项，再一步一步往下走。
    /// - Mac：`steps-begin <先有几项>` 写下这一轮到此刻的过程；`steps-go <几步> <隔几秒>` 往下走，写完每一步记 `step-wrote n=`（此刻共几项）。
    /// - 手机：`steps-watch [open]` 从此读到的项数一变就记 `step-seen n=`；`open` 是手机开着这条会话。
    enum Steps {
        private static let name = DebugScene.longChat
        private static var round = DebugScene.RunningRound(asking: you, before: 0)
        private static let you = ChatMessage(sessionID: name, entryID: "steps", seq: 1, role: .user, text: DebugScene.longChatPrompt(1), at: .now)

        static func command(_ words: [String], _ workspace: Workspace) async -> Bool {
            let store = workspace.services.store, host = workspace.services.hostID
            do {
                switch words.first {
                case "steps-begin":
                    round = DebugScene.RunningRound(asking: you, before: Int(words[1])!)
                    try await write(.tool, [you], store, host)
                case "steps-go":
                    for step in 0..<Int(words[1])! {
                        await Task.wait(for: .seconds(Double(words[2])!))
                        round.go(DebugScene.runningStep(step, "steps"))
                        try await write(step % 2 == 0 ? .tool : .thinking, [], store, host)
                    }
                case "steps-watch":
                    if words.last == "open" { try await store.recordViewing(device: "sync-bench-phone", sessionIDs: [name], cue: false) }
                    Task { await watch(store) }
                default: return false
                }
            } catch {
                mark("bench-error", ["what": "\(words[0])：\(error.localizedDescription)"])
            }
            return true
        }

        private static func watch(_ store: CueStore) async {
            let name = name
            do {
                for try await count in store.observe({ try $0.sessionWithProcess(name)?.pendingTools?.items.count }) { mark("step-seen", ["n": count ?? 0]) }
            } catch {
                mark("bench-error", ["what": "读在跑的过程：\(error.localizedDescription)"])
            }
        }

        private static func write(_ state: WorkState, _ messages: [ChatMessage], _ store: CueStore, _ host: String) async throws {
            _ = try await DebugScene.demoRecorder(store, host: host, minInterval: .zero).update(
                sessionID: name, state: state, detail: state == .tool ? "bash · pnpm test case\(round.tools.items.count)" : nil, title: name, directory: name)
            try await store.writeTranscript(SessionTranscript(
                sessionID: name, messages: messages + round.takeOver(), recap: Recap(pendingPrompt: you.text, pendingTools: round.tools)))
            mark("step-wrote", ["n": (round.tools.earlier ?? 0) + round.tools.items.count])
        }
    }
}
#endif
