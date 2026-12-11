#if DEBUG
#if os(macOS)
import AppKit
import CueBridge
#endif

extension DebugSceneEntry {
    /// settings：设置页。配 `-CuePadDemo YES` 时 Cue 运行在演示的 Mac Studio 上；Mac 上配 `-CuePadConnected YES` 先把各家接进隔离目录
    /// （Antigravity 的目录跟着 HOME，隔离目录要连 `-CuePadAgentHome` 一起给才接得上）。
    static let settings = DebugSceneEntry("settings") { workspace, _ in
        #if os(macOS)
        await DebugScene.seedDemo(workspace.services)
        if DebugScene.args.connected { await DebugScene.connectAgents(workspace.services) }
        workspace.select(.settings)
        #else
        if DebugScene.args.demo { await DebugScene.seedCue(workspace.services) }
        workspace.select(.settings)
        #endif
    }

    #if os(macOS)
    /// agentsetup：首次打开的接入面板（接入 Agent 并启用 Cue；配 `-CuePadAgentHome <空目录>` 看一家都没装时的安装与登录，配 `-CuePadSync newmac` 看换新 Mac 时 Cue 那一行在等）。
    /// `-CuePadConnected YES`：几家先都接进隔离目录，看第二步（技能与规则收到一处）；面板打开后自己再检测一遍，等它检测完再拍。
    static let agentSetup = DebugSceneEntry("agentsetup") { workspace, _ in
        let connected = DebugScene.args.connected
        if connected {
            await DebugScene.connectAgents(workspace.services)
            await DebugScene.seedDemo(workspace.services)
            await workspace.recheckAgents()
        }
        workspace.showsSetup = true
        if connected { await Task.wait(for: .seconds(3)) }
    }

    /// connected：几家 Agent 接进隔离目录、打开进展页，看接入后的会话与新会话里选 Agent；`-CuePadFolder <路径>` 再建一个绑着这个文件夹的项目（隔离实例里真跑 Cue 派活用）。
    static let connected = DebugSceneEntry("connected") { workspace, _ in
        await DebugScene.connectAgents(workspace.services)
        await DebugScene.bindFolderIfAsked(workspace.services.store)
        workspace.show(.progress)
    }

    /// update：侧栏底下出现更新钮，停在 `-CuePadUpdate` 那一步（默认下好一版）；配 `-CuePadUpdateOpen YES` 点开看气泡。
    static let update = DebugSceneEntry("update") { workspace, _ in
        let services = workspace.services
        if DebugScene.args.update == "waiting" {
            for name in ["update-a", "update-b"] {
                services.bridge.attach(Session.demo(sessionID: name, agent: .claudeCode, cwd: URL(filePath: "/"), state: .thinking), via: DebugScene.mute)
            }
        }
        services.updates.checkInBackground()
        if DebugScene.args.update == "waiting" { services.updates.act() }
    }
    #endif
}
#endif
