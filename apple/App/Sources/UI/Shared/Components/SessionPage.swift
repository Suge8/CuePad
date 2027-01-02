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
    @Namespace var zoom
    #endif
    /// 从还没有对话的任务打开的，那件任务
    @State var opened: TaskDraft?
    @State private var stored: SessionDigest?
    @State private var lastSeen: SessionState?
    @State var task: SessionTaskLink?
    @State var follow: ChatFollow
    @State private var derived = ChatDerived()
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
        .modifier(SessionLiveWatch(id: id, session: session))
        #endif
        .modifier(SessionSeen(id: id, session: session, rests: draft == nil ? { follow.rests } : nil, away: $away))
    }

    /// 对话与回复框，和还没有对话时底下的那片天。
    private func page(_ session: SessionState?, _ digest: SessionDigest?, _ chat: ChatDerived.Facts) -> some View {
        reply(session, digest, chat)
            .background { if let opened, !opened.closed, opened.sky != .gone { TaskSky(draft: opened, begun: draft == nil) } }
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
}

private struct DigestKey: Equatable {
    var id: UUID
    var sessionID: String?
}
