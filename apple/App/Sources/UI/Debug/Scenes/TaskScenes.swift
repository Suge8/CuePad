#if DEBUG
import CueStore
import Foundation

extension DebugSceneEntry {
    /// task：点进一件任务（`Workspace.enter`）。没给是第一件还没开始的，`-CuePadTask <标题开头>` 指定那一件，做完了的也认（没经过对话的配 `-CuePadCanvasSteps YES`）。
    /// `-CuePadSpeech press` 停几秒后替你按发送（配 `-CuePadDemoMac YES`：演示 Mac 真的开一条会话、回一轮）；`-CuePadLaunchFailed YES`：刚发出、没开成。
    /// more（iOS）：进行中第一条的"⋯ 更多"气泡（任务行左滑那一下，没有落点），`-CuePadTurnCycle YES` 配 more、search 就绪后来回翻页、换范围。
    static let task = DebugSceneEntry("task", "more") { workspace, _ in
        try await DebugScene.enterTaskScene(workspace)
    }
}

extension DebugScene {
    fileprivate static func enterTaskScene(_ workspace: Workspace) async throws {
        let store = workspace.services.store
        await seedCanvasSteps(store)
        #if os(iOS)
        if scene == "more" {
            if let task = try await store.tasks(.inProgress, .todo).flatMap(\.tasks).first {
                workspace.moreCard = CardMoreRequest(card: task, source: .unanchored)
            }
            return
        }
        #else
        try await borrowDemoAgents(workspace.services)
        #endif
        let tasks = try await store.tasks(.todo, .inProgress, .done).flatMap(\.tasks)
        guard let task = tasks.first(where: { task in args.task.map(task.title.hasPrefix) ?? (task.status == .todo && task.parentID == nil && task.piSessionID == nil) })
        else { throw Unmet("这个库里没有要打开的那件任务") }
        if args.longTask { try await lengthen(task, in: store) }
        workspace.enter(task: task.id)
        if args.launchFailed {
            await workspace.launch(workspace.sessionLaunching(.card(try await store.workingLeaf(of: task.id).id))) { _, _, _ in
                throw SendError.notDelivered(String(localized: "Pi 没装在这台 Mac 上", table: "Demo"))
            }?.value
        }
    }
}
#endif
