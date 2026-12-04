#if DEBUG
extension DebugSceneEntry {
    /// progress：进展页的看板。配 `-CuePadDemo YES` 写入演示会话与 Cue 的等你，推进中的带会话状态；`-CuePadProject` 先把范围设成它（iOS）。
    /// newtask：同 progress，再点开待办的"＋"（记任务的输入框）。`-CuePadStream YES -CuePadSession <会话名>`：看板开着时那个会话一轮一轮追加（量看板跟着流式的开销）。
    static let progress = DebugSceneEntry("progress", "newtask") { workspace, project in
        let services = workspace.services
        #if os(macOS)
        await DebugScene.seedDemo(services)
        if DebugScene.args.demo { await DebugScene.seedBusyBoard(services.store) }
        #else
        if DebugScene.args.demo {
            await DebugScene.seedCue(services)
            await DebugScene.seedBusyBoard(services.store)
        }
        workspace.projectScope = project
        #endif
        await DebugScene.seedCanvasSteps(services.store)
        workspace.show(.progress)
        if DebugScene.scene == "newtask" { workspace.openNewTask() }
        if DebugScene.args.driveOpts.stream, let session = DebugScene.args.session { Task { await DebugScene.stream(session, store: services.store) } }
    }

    /// sessions：会话在会话条上的进展（Mac，给了 `-CuePadProject` 先把项目范围设成它）；iOS 是搜索页的会话一栏（在线的与历史的会话行）。
    static let sessions = DebugSceneEntry("sessions") { workspace, project in
        #if os(macOS)
        await DebugScene.seedDemo(workspace.services)
        workspace.projectScope = project
        workspace.show(.progress)
        #else
        if DebugScene.args.demo { await DebugScene.seedCue(workspace.services) }
        workspace.openSearch()
        #endif
    }
}
#endif
