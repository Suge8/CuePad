import CueStore
import SwiftUI

/// 这一页此刻在不在人眼前，与跟着它做的：记已读、告诉对话（`ChatLook`）、离开够久了让页知道。自成一层：离开、回来时重算的只有这里，不带上整页。
struct SessionSeen: ViewModifier {
    let id: UUID
    let session: SessionState?
    /// 离开时停没停在最新处；还没有对话的那一页是 nil
    let rests: (() -> Bool)?
    @Binding var away: Bool
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    /// 人看到过这一页（`seeing` 为真过）
    @State private var watched = false

    /// 人此刻看得见这一页，只按 `ViewerKeeper.viewing` 那一处：导航最上面的会话页、窗口看得见、人在跟前、手机在前台。
    /// 已读只按它记，不按这一页建没建出来（预热时它建在看不见的地方）。
    private var seeing: Bool { services.viewer.viewing.sessions.contains { $0.id == id } }

    private struct Seeing<Key: Equatable>: Equatable {
        let key: Key
        let seeing: Bool
    }

    func body(content: Content) -> some View {
        content
            .chatLooked(seeing)
            .task(id: Seeing(key: session?.sessionID, seeing: seeing)) {
                guard seeing, let session else { return }
                watched = true
                markSeen(session)
            }
            .task(id: Seeing(key: session?.stateSince, seeing: seeing)) { if seeing, let session, !session.runtimeState.isWorking { markSeen(session) } }
            // 等推入别的页、窗口盖上来的那一段动画过去：这一页在那之前还露着
            .task(id: Seeing(key: id, seeing: seeing)) {
                guard !seeing, let rests else { return away = false }
                guard (try? await Task.sleep(for: .milliseconds(600))) != nil else { return }
                away = rests()
            }
            // 不再看着时记一次：页还在（换格、盖住、进后台）走 onChange，拆掉时走 onDisappear（拆掉那一下 `seeing` 可能已先变假）
            .onChange(of: seeing) { was, _ in if was, let session { markSeen(session) } }
            .onDisappear { if watched, let session { markSeen(session) } }
    }

    private func markSeen(_ session: SessionState) {
        let store = services.store, id = session.sessionID
        workspace.attempt { try await store.markSessionSeen(id) }
    }
}

#if os(iOS)
/// 他开着这条会话时问它那台 Mac 有没有预览。
struct SessionLiveWatch: ViewModifier {
    let id: UUID
    let session: SessionState?
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.windowPhase) private var window

    private struct Watch: Equatable {
        let sessionID: String
        let host: String
    }

    private var watch: Watch? {
        // 那台 Mac 关了手机遥控：它不答预览，不去问（回复栏上写着为什么）
        guard let session, window.now == .active, session.away(at: services.speech)?.remoteOff != true, workspace.shownSessions.contains(where: { $0.id == id }) else { return nil }
        return Watch(sessionID: session.sessionID, host: session.hostID)
    }

    func body(content: Content) -> some View {
        content.task(id: watch) { if let watch { await services.liveRemote.watch(watch.sessionID, on: watch.host) } }
    }
}
#endif
