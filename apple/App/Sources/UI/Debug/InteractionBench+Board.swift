#if os(macOS) && DEBUG
import AppKit
import CueStore

/// 看板这一页上的几下（`-CuePadBench interact`，宽屏阈值之前），按 `measure` 的口径量一轮点按：
/// - 看板⇄会话：从看板开一个会话（主区换成会话页）、再点会话条的"进展"回来，走点击的同一条路（`openSession`、`selectPane`）。
/// - 点完成、连点三件、点完成·会话页：走按钮的同一条路（`Workspace.finish`），从按下量到光走完、卡落定。
/// - Cue 面板：点 Cue 栏头头像那一块开合（`CueTitle` 交出的同一个开关，`debugExposesCuePanel`），与 iOS 那两项同名。
extension InteractionBench {
    static func measureBoard(_ workspace: Workspace, sessions: [String], only: Set<String>?, step: (String, () -> Void) async -> Void) async {
        func wants(_ names: String...) -> Bool { only.map { !$0.isDisjoint(with: names) } ?? true }
        let settings = workspace.services.settings
        settings.railExpanded = true
        settings.cueOpen = true
        if wants("看板→会话", "会话→看板"), let session = sessions.first {
            workspace.selectPane(.progress)
            await Task.wait(for: .seconds(1))
            for _ in 0..<2 {
                await step("看板→会话") { workspace.openSession(SessionState.recordID(sessionID: session), sessionID: session) }
                await step("会话→看板") { workspace.selectPane(.progress) }
            }
        }
        if wants("点完成", "连点三件", "点完成·会话页") {
            await DebugScene.seedCue(workspace.services)
            await DebugScene.running("摆出等他的几件") { try await DebugScene.seedFinish(workspace.services) }
            func finish(_ session: String) {
                guard let ask = workspace.services.sessionFeed.board.held.flatMap(\.asks).first(where: { $0.id == session }) else { return }
                DebugScene.note("press \(session)")
                workspace.attempt { try await workspace.finish(ask.agent) }
                Task {
                    for wait in [150, 350, 2500] { await Task.wait(for: .milliseconds(wait)); DebugScene.note("memory +\(wait)") }
                }
            }
            let names = DebugScene.finishNames
            workspace.selectPane(.progress)
            await Task.wait(for: .seconds(2))
            await step("点完成") { finish(names[0]) }
            await step("点完成") { finish(names[1]) }
            await step("连点三件") {
                Task {
                    for name in names[2..<5] {
                        finish(name)
                        await Task.wait(for: .milliseconds(200))
                    }
                }
            }
            workspace.openSession(SessionState.recordID(sessionID: names[5]), sessionID: names[5])
            await Task.wait(for: .seconds(2))
            await step("点完成·会话页") { finish(names[5]) }
        }
        if wants("展开 Cue 面板", "收起 Cue 面板") {
            workspace.selectPane(.progress)
            await Task.wait(for: .seconds(1))
            for _ in 0..<2 {
                await step("展开 Cue 面板") { DebugScene.toggleCuePanel() }
                await step("收起 Cue 面板") { DebugScene.toggleCuePanel() }
            }
        }
    }
}
#endif
