#if DEBUG
import CueStore
import Foundation

extension DebugSceneEntry {
    /// session：整页打开 `-CuePadSession <会话名>`（iOS 默认 homepage；`-CuePadNotify YES` 走点锁屏通知的那条路进去；`-CuePadStream YES` 像真 Agent 一轮一轮追加）。
    /// 配 `-CuePadDemo YES` 写入 Mac 同步来的演示会话（`DebugScene+SessionDemo.swift`）；长对话见 `DebugScene+LongChat.swift`。
    /// send（iOS）：带着一张卡进 `-CuePadSession <会话名>` 的那条会话，卡已经附在回复框里。
    static let session = DebugSceneEntry("session", "send") { workspace, project in
        try await DebugScene.openSession(workspace, project: project)
    }
}

extension DebugScene {
    fileprivate static func openSession(_ workspace: Workspace, project: UUID?) async throws {
        let store = workspace.services.store
        #if os(macOS)
        await seedDemo(workspace.services)
        if let id = sessionToOpen {
            workspace.show(.session(id))
            if args.works, let session = workspace.liveSession { workspace.toggleWorks(of: session.id) }
            if args.driveOpts.stream { Task { await stream(id, store: store) } }
            if args.driveOpts.speak { Task { await speak(id, services: workspace.services) } }
        }
        #else
        if scene == "send" {
            guard let id = try await card(in: project ?? Project.defaultID, store: store), let card = try await store.card(id) else { throw Unmet("这个项目里没有灵感") }
            guard let title = args.session, let session = try await store.sessionState(title) else { throw Unmet("send 画面要带 -CuePadSession") }
            workspace.services.settings.replyDraftBinding(for: session.id).wrappedValue.attach(card)
            workspace.openSession(session.id, sessionID: session.sessionID)
            return
        }
        let title = args.session ?? "homepage"
        if args.demo { await seedCue(workspace.services) }
        guard let session = try await store.sessionState(title) else { throw Unmet("这个库里没有叫 \(title) 的会话") }
        if args.notify {
            workspace.open(DeepLink.session(session.id))
        } else {
            workspace.openSession(session.id, sessionID: session.sessionID)
        }
        if args.works { workspace.toggleWorks(of: session.id) }
        if args.driveOpts.stream { Task { await stream(session.sessionID, store: store) } }
        #endif
    }
}
#endif
