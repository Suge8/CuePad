import CueStore
import SwiftUI

/// 一条对话。任务还没有对话时也是这一页：天上停着它那架纸飞机，写好的那句在输入框里（`TaskDraft`）；有了对话，天散开，同一页接着就是那条对话。
struct SessionPage: View {
    let route: SessionRoute
    var column = Workspace.Column.main
    @Environment(Workspace.self) private var workspace

    init(_ route: SessionRoute, column: Workspace.Column = .main) {
        self.route = route
        self.column = column
    }

    var body: some View {
        SessionPageBody(workspace.current(route), column: column).id(route.page)
    }
}

struct SessionPageBody: View {
    let route: SessionRoute
    let column: Workspace.Column
    @Environment(Workspace.self) var workspace
    @Environment(AppServices.self) var services
    @Environment(\.palette) private var palette
    #if os(iOS)
    @Environment(\.scenePhase) private var phase
    @Namespace var zoom
    #endif
    /// 从还没有对话的任务打开的，那件任务
    @State var opened: TaskDraft?
    @State private var stored: SessionDigest?
    @State private var lastSeen: SessionState?
    @State var task: SessionTaskLink?
    @State var follow: ChatFollow
    @State private var derived = ChatDerived()
    @State var secondary = Self.dockAtOnce
    /// 人看到过这一页（`seeing` 为真过）
    @State private var watched = false
    /// 他离开这一页了，离开时没翻开别处（`ChatFollow.rests`）：摆着的可以收进经过（`ChatDerived`）。往上翻着看到一半离开的不收，回来还在原处
    @State private var away = false
    /// 他要回去的那条回复：点了回复框上的批注、作品页上的一句（`ChatDerived`）
    @State private var sought: UUID?

    init(_ route: SessionRoute, column: Workspace.Column) {
        self.route = route
        self.column = column
        _opened = State(initialValue: route.unbegun.map(TaskDraft.init))
        _stored = State(initialValue: route.seed?.value)
        _lastSeen = State(initialValue: route.seed?.value.session)
        _follow = State(initialValue: ChatFollow(toward: route.finish))
    }

    var id: UUID { route.id }
    private var sessionID: String? { route.sessionID }

    /// 还没有对话的那件任务
    var draft: TaskDraft? { route.unbegun == nil ? nil : opened }

    /// 读到的这条对话。任务刚有了会话的那一帧，先用换过来时读好的那一份
    var known: SessionDigest? { route.unbegun != nil ? nil : stored?.id == id ? stored : route.seed?.value }

    var body: some View {
        let digest = shown
        let session = digest?.session ?? (lastSeen?.id == id ? lastSeen : nil)
        let chat = derived.refresh(
            known == nil ? nil : digest, at: services.speech, noted: Set(services.settings.replyNotes(for: id).map(\.entry)), sought: sought, away: away)
        let name = digest?.name(at: services.speech) ?? TaskName(title: nil, session: session?.title).or(place: session?.folder)
        Group {
            if workspace.layout == .wide {
                page(session, digest, chat)
                    .underHead(Chrome.band)
                    .overlay(alignment: .top) { paneHead(session, digest, name) }
            } else {
                #if os(iOS)
                page(session, digest, chat)
                    .modifier(narrowHead(session, digest, name))
                    .worksCover(id, zoom: zoom)
                    .livePhoneCover(id, zoom: zoom)
                #endif
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.desk)
        .background { if let draft { TaskDraftReading(draft: draft) } }
        #if os(macOS)
        .task {
            await NextFrame.drawn()
            secondary = true
        }
        #endif
        .observing(services.store, id: DigestKey(id: id, sessionID: sessionID ?? session?.sessionID), into: $stored, from: route.seed, onError: workspace.fail) {
            [id, sessionID = sessionID ?? session?.sessionID] store in try SessionDigest.read(id, sessionID: sessionID, from: store)
        }
        .observing(services.store, id: SessionTaskLink.Key(session: session?.sessionID, project: session?.projectID), into: $task, onError: workspace.fail) {
            [session] store in try SessionTaskLink.read(sessionID: session?.sessionID ?? "", project: session?.projectID, from: store)
        }
        .onChange(of: known, initial: true) { _, known in
            guard let known, let session = known.session else { return }
            lastSeen = session
            DebugHooks.mark("content")
            workspace.launching.observed(SendingTarget(session)) { id in
                known.deliveries.contains { $0.id == id } || known.messages.last { $0.deliveryID == id } != nil
            }
        }
        .requestsTranscript(known)
        .onChange(of: workspace.chatSought) { _, sought in if let sought, sought.session == id { reveal(sought.entry, work: sought.work, in: chat) } }
        #if os(iOS)
        .debugDrivesHeader($follow)
        .task(id: liveWatch(session)) { if let watch = liveWatch(session) { await services.liveRemote.watch(watch.sessionID, on: watch.host) } }
        #endif
        .task(id: Seeing(key: session?.sessionID, seeing: seeing)) {
            guard seeing, let session else { return }
            watched = true
            markSeen(session)
        }
        .task(id: Seeing(key: session?.stateSince, seeing: seeing)) { if seeing, let session, !session.runtimeState.isWorking { markSeen(session) } }
        // 等推入别的页、窗口盖上来的那一段动画过去：这一页在那之前还露着
        .task(id: Seeing(key: id, seeing: seeing)) {
            guard !seeing, draft == nil else { return away = false }
            guard (try? await Task.sleep(for: .milliseconds(600))) != nil else { return }
            away = follow.rests
        }
        // 不再看着时记一次：页还在（换格、盖住、进后台）走 onChange，拆掉时走 onDisappear（拆掉那一下 `seeing` 可能已先变假）
        .onChange(of: seeing) { was, _ in if was, let session { markSeen(session) } }
        .onDisappear { if watched, let session { markSeen(session) } }
    }

    /// 对话与回复框，和还没有对话时底下的那片天。
    private func page(_ session: SessionState?, _ digest: SessionDigest?, _ chat: ChatDerived.Facts) -> some View {
        reply(session, digest, chat)
            .background { if let opened, !opened.closed, opened.sky != .gone { TaskSky(draft: opened, begun: draft == nil) } }
    }

    /// 人此刻看得见这一页，只按 `ViewerKeeper.viewing` 那一处：导航最上面的会话页、窗口看得见、人在跟前、手机在前台。
    /// 已读只按它记，不按这一页建没建出来（预热时它建在看不见的地方）。
    var seeing: Bool { services.viewer.viewing.sessions.contains { $0.id == id } }

    private struct Seeing<Key: Equatable>: Equatable {
        let key: Key
        let seeing: Bool
    }

    #if os(iOS)
    private struct LiveWatch: Equatable {
        let sessionID: String
        let host: String
    }

    private func liveWatch(_ session: SessionState?) -> LiveWatch? {
        // 那台 Mac 关了手机遥控：它不答预览，不去问（回复栏上写着为什么）
        guard let session, phase == .active, session.away(at: services.speech)?.remoteOff != true, workspace.shownSessions.contains(where: { $0.id == id }) else { return nil }
        return LiveWatch(sessionID: session.sessionID, host: session.hostID)
    }
    #endif

    private func markSeen(_ session: SessionState) {
        let store = services.store, id = session.sessionID
        workspace.attempt { try await store.markSessionSeen(id) }
    }

    private var shown: SessionDigest? {
        #if os(macOS)
        let live = sessionID.flatMap { services.bridge.slot(sessionID: $0)?.session }
        guard let live else { return known }
        let project = workspace.catalog?.project(workspace.sessionProjects.byConnection[live.id])
        return (known ?? SessionDigest(id: id)).hosted(live, hostID: services.hostID, project: project)
        #else
        known
        #endif
    }

    /// 到对话里那一处。还没答完的那一轮就在最末
    func reveal(_ entry: UUID, work: UUID?, in chat: ChatDerived.Facts) {
        guard chat.items.contains(where: { $0.holds(entry) }) else { return follow.jumpToNewest() }
        sought = entry
        follow.seek(entry, work: work)
    }

    #if os(macOS)
    private static let dockAtOnce = false
    #else
    private static let dockAtOnce = true
    #endif
}

private struct DigestKey: Equatable {
    var id: UUID
    var sessionID: String?
}
