import CueStore
import SwiftUI

struct SessionPage: View {
    let route: SessionRoute
    var column = Workspace.Column.main

    init(_ route: SessionRoute, column: Workspace.Column = .main) {
        self.route = route
        self.column = column
    }

    var body: some View {
        SessionPageBody(route, column: column).id(route.id)
    }
}

private struct SessionPageBody: View {
    let id: UUID
    let sessionID: String?
    let column: Workspace.Column
    private let seed: Snapshot<SessionDigest>?
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    #if os(iOS)
    @Environment(\.scenePhase) private var phase
    @Namespace private var zoom
    #endif
    @State private var stored: SessionDigest?
    @State private var lastSeen: SessionState?
    @State private var task: SessionTaskLink?
    @State private var follow = ChatFollow()
    @State private var derived = ChatDerived()
    @State private var secondary = Self.dockAtOnce
    /// 人看到过这一页（`seeing` 为真过）
    @State private var watched = false
    /// 他在这一页上看见过它在跑
    @State private var sawRunning = false
    /// 已经带他停到过等他定的那一句的回复：切走再回来不再挪他
    @State private var led: UUID?
    /// 他离开这一页了，离开时对话停在最新处：摆着的可以收进经过（`ChatDerived`）。往上翻着看到一半离开的不收，回来还在原处
    @State private var away = false
    /// 他点了回复框上的批注要回去的那条回复（`ChatDerived`）
    @State private var sought: UUID?

    init(_ route: SessionRoute, column: Workspace.Column) {
        id = route.id
        sessionID = route.sessionID
        seed = route.seed
        self.column = column
        _stored = State(initialValue: route.seed?.value)
        _lastSeen = State(initialValue: route.seed?.value.session)
    }

    var body: some View {
        let digest = shown
        let session = digest?.session ?? lastSeen
        let chat = derived.refresh(
            stored == nil ? nil : digest, at: services.speech, noted: Set(services.settings.replyNotes(for: id).map(\.entry)), sought: sought, away: away)
        let name = digest?.name(at: services.speech) ?? TaskName(title: nil, session: session?.title).or(place: session?.folder)
        Group {
            if workspace.layout == .wide {
                reply(session, digest, chat)
                    .underHead(Chrome.band)
                    .overlay(alignment: .top) {
                        if let session {
                            PaneHead {
                                PaneTitle(
                                    crumb: .init(digest?.project, in: workspace), title: name.title, step: name.step,
                                    handle: pane, close: workspace.isSplit ? { workspace.closeColumn(column) } : nil,
                                    menu: { if secondary { menu(session, digest) } },
                                    marks: { SessionPaneMarks(session: session, ended: session.staysEnded(by: digest?.delivery, at: services.speech), done: finished(session, digest), tier: digest?.tier.map { CueTierButton(sessionID: session.sessionID, tier: $0) }) },
                                    tools: { if let route = workspace.session(in: column) { LivePreviewTool(session: route) } })
                            }
                            .contextMenu { if secondary { menu(session, digest) } }
                        } else if stored != nil, workspace.isSplit {
                            PaneHead { PaneTitle(title: String(localized: "会话"), handle: pane, close: { workspace.closeColumn(column) }) }
                        }
                    }
            } else {
                #if os(iOS)
                reply(session, digest, chat)
                    .modifier(SessionHeader(
                        follow: $follow, title: name.title,
                        menu: session.map { menu($0, digest, tier: digest?.tier) },
                        detail: session.map { SessionSubtitle(session: $0, step: name.step, delivery: digest?.delivery, tier: digest?.tier, ending: ending(digest), done: finished($0, digest)) },
                        trailing: LivePhoneTool(session: id, zoom: zoom)))
                    .livePhoneCover(id, zoom: zoom)
                #endif
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.desk)
        #if os(macOS)
        .task {
            await NextFrame.wait()
            await NextFrame.wait()
            secondary = true
        }
        #endif
        .observing(services.store, id: DigestKey(id: id, sessionID: sessionID ?? lastSeen?.sessionID), into: $stored, from: seed, onError: workspace.fail) {
            [id, sessionID = sessionID ?? lastSeen?.sessionID] store in try SessionDigest.read(id, sessionID: sessionID, from: store)
        }
        .observing(services.store, id: SessionTaskLink.Key(session: session?.sessionID, project: session?.projectID), into: $task, onError: workspace.fail) {
            [session] store in try SessionTaskLink.read(sessionID: session?.sessionID ?? "", project: session?.projectID, from: store)
        }
        .onChange(of: stored, initial: true) { _, stored in
            guard let stored, let session = stored.session else { return }
            lastSeen = session
            DebugHooks.mark("content")
            workspace.launching.observed(SendingTarget(session)) { id in
                stored.deliveries.contains { $0.id == id } || stored.messages.last { $0.deliveryID == id } != nil
            }
        }
        .requestsTranscript(stored)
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
        // 停在等他定的那一句。会话的状态、归不归 Cue、这段回答的正文分几路到，等齐了才停；这一轮是他看着跑完的不挪他，往上翻着的也不挪
        .onChange(of: seeing && session?.runtimeState.isWorking == true, initial: true) { _, running in if running { sawRunning = true } }
        .task(id: Seeing(key: ask(session, digest).flatMap { _ in chat.items.last { $0.role == .pi }?.id }, seeing: seeing)) {
            guard seeing else { return sawRunning = false }
            guard ask(session, digest) != nil, !sawRunning, follow.atNewest, let reply = chat.items.last(where: { $0.role == .pi }), reply.id != led else { return }
            led = reply.id
            follow.seek(reply.id, landing: .ask)
        }
        // 等推入别的页、窗口盖上来的那一段动画过去：这一页在那之前还露着
        .task(id: seeing) {
            guard !seeing else { return away = false }
            guard (try? await Task.sleep(for: .milliseconds(600))) != nil else { return }
            away = follow.atNewest
        }
        // 不再看着时记一次：页还在（换格、盖住、进后台）走 onChange，拆掉时走 onDisappear（拆掉那一下 `seeing` 可能已先变假）
        .onChange(of: seeing) { was, _ in if was, let session { markSeen(session) } }
        .onDisappear { if watched, let session { markSeen(session) } }
    }

    /// 人此刻看得见这一页，只按 `ViewerKeeper.viewing` 那一处：导航最上面的会话页、窗口看得见、人在跟前、手机在前台。
    /// 已读只按它记，不按这一页建没建出来（预热时它建在看不见的地方）。
    private var seeing: Bool { services.viewer.viewing.sessions.contains { $0.id == id } }

    /// 停下来留给他的，那段回答里等他定的那一句：同外层那句出自同一处（`AwaitedLine`）；没有问他的就不停。
    private func ask(_ session: SessionState?, _ digest: SessionDigest?) -> String? {
        guard let session, workspace.shownOnPage(session, delivery: digest?.delivery).status == .awaitsReply, case .reply(_, let asked) = session.awaited else { return nil }
        return asked
    }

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
        guard let session, phase == .active, session.remoteOff(at: services.speech) == nil, workspace.shownSessions.contains(where: { $0.id == id }) else { return nil }
        return LiveWatch(sessionID: session.sessionID, host: session.hostID)
    }
    #endif

    /// 这一页是哪一块。不按第几格去问：被原地换下、垫在新块底下的那一会儿，那一格已经是新的会话。
    private var pane: WideNavigation.Pane { .session(SessionRoute(id: id, sessionID: sessionID)) }

    private func markSeen(_ session: SessionState) {
        let store = services.store, id = session.sessionID
        workspace.attempt { try await store.mark(.sessionSeen(id)) }
    }

    private var shown: SessionDigest? {
        #if os(macOS)
        let live = sessionID.flatMap { services.bridge.slot(sessionID: $0)?.session }
        guard let live else { return stored }
        let project = workspace.catalog?.project(workspace.sessionProjects.byConnection[live.id])
        return (stored ?? SessionDigest(session: nil, project: nil, deliveries: [])).hosted(live, hostID: services.hostID, project: project)
        #else
        stored
        #endif
    }

    /// 它那件事做完了，也没在接着做：是哪件。
    private func finished(_ session: SessionState, _ digest: SessionDigest?) -> UUID? {
        guard let task = digest?.task, task.isDone, !session.runtimeState.isWorking else { return nil }
        return task.id
    }

    private func ending(_ digest: SessionDigest?) -> Bool {
        MacDelivery.endProgress(digest?.deliveries ?? [], at: services.speech)?.inTransit == true
    }

    /// 宽屏的胶囊里名字前面就是项目（`PaneCrumb`），菜单不再写一遍。
    private func menu(_ session: SessionState, _ digest: SessionDigest?, tier: CueTier? = nil) -> SessionMenuItems {
        let place = workspace.layout == .wide && digest?.project != nil ? nil : SessionPlace.menuTitle(of: session, project: digest?.project)
        return SessionMenuItems(session: session, place: place, task: task, pin: digest?.task, tier: tier)
    }

    private func reply(_ session: SessionState?, _ digest: SessionDigest?, _ chat: ChatDerived.Facts) -> some View {
        FloatingReply {
            self.chat(session, digest, chat).changeSwell(digest?.task?.id)
        } reply: {
            if let session {
                Group {
                    #if os(macOS)
                    if secondary {
                        dock(session, digest, chat)
                    } else {
                        Color.clear.frame(height: ComposerMetrics.openOneLine)
                    }
                    #else
                    VStack(spacing: 0) {
                        DockedCard(workspace.ideaDock.flatMap { $0.session == id ? $0 : nil }) { IdeaDockCard(dock: $0) }
                        dock(session, digest, chat).modifier(CompactAway(follow: $follow))
                    }
                    #endif
                }
                #if os(macOS)
                .replyTray()
                .padding(.horizontal, Spacing.page)
                #else
                .padding(.horizontal, Spacing.group)
                #endif
                .frame(maxWidth: Spacing.reading)
                .animation(Motion.fade, value: session.question)
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func dock(_ session: SessionState, _ digest: SessionDigest?, _ chat: ChatDerived.Facts) -> SessionDock {
        SessionDock(session: session, digest: digest, chat: chat, finished: finished(session, digest) != nil, revealNote: { note in
            sought = note.entry
            follow.seek(note.entry)
        }, go: { workspace.openSession($0.id, sessionID: $0.sessionID, in: column) }) { follow.sent() }
    }

    /// 读到库再整段出现：对话从空变满不算"新内容"，不逐条淡入。读到前也排一个真的视图：这一页的 `.task` 与读库的 `.observing` 要等视图出现才启动。
    private func chat(_ session: SessionState?, _ digest: SessionDigest?, _ chat: ChatDerived.Facts) -> some View {
        Group {
            if stored != nil, let digest {
                if let session {
                    #if os(macOS)
                    SessionChat(session: session, digest: digest, readingWidth: Spacing.reading, inset: Spacing.page, chat: chat, follow: $follow,
                                slot: sessionID.flatMap { services.bridge.slot(sessionID: $0) })
                        .id(chat.tidied)
                        .replyNotes(session: session.id, messages: digest.messages)
                    #else
                    SessionChat(session: session, digest: digest, readingWidth: Spacing.reading, inset: Spacing.page, chat: chat, follow: $follow)
                        .id(chat.tidied)
                        .replyNotes(session: session.id, messages: digest.messages)
                    #endif
                } else {
                    EmptyState(mascot: .search, title: "找不到这个会话", message: "Mac 上这个会话的文件可能已经删掉了")
                        .padding(.horizontal, Spacing.page)
                        .frame(maxHeight: .infinity)
                }
            } else {
                Color.clear
            }
        }
        .environment(\.chatAsk, ask(session, digest))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension SessionPageBody {
    #if os(macOS)
    fileprivate static let dockAtOnce = false
    #else
    fileprivate static let dockAtOnce = true
    #endif
}

#if os(iOS)
/// 修饰器重算时它包着的内容不跟着重算：跟随在滚动的每次起止、越线时都变，只让这一层读它。
private struct SessionHeader<Items: View, Detail: View, Trailing: View>: ViewModifier {
    @Binding var follow: ChatFollow
    let title: String
    let menu: Items?
    let detail: Detail?
    let trailing: Trailing

    func body(content: Content) -> some View {
        content.floatingHeader(.verbatim(title), hidden: !follow.showsHeader, reveal: { follow.reveal() }) {
            if let menu { menu }
        } detail: {
            if let detail { detail }
        } trailing: {
            trailing
        }
    }
}

private struct CompactAway: ViewModifier {
    @Binding var follow: ChatFollow

    func body(content: Content) -> some View { content.environment(\.replyCompact, !follow.atNewest) }
}
#endif

private struct DigestKey: Equatable {
    var id: UUID
    var sessionID: String?
}

/// 会话胶囊里名字后面的记号：工作目录的分支、已休眠、交给 Cue 的那一档。
private struct SessionPaneMarks: View {
    let session: SessionState
    let ended: Bool
    /// 它那件事做完了：写「已完成」，不写随之而来的休眠
    let done: UUID?
    let tier: CueTierButton?
    @Environment(\.palette) private var palette
    #if os(macOS)
    @Environment(Workspace.self) private var workspace
    #endif

    var body: some View {
        Group {
            #if os(macOS)
            if let head = GitHeads.shared.known[session.sessionID] { branch(head).transition(.opacity) }
            #endif
            if let done {
                // 右边那颗先让开，字再显出来，不叠在它上面
                DoneNote(work: done).font(Typography.caption).lineLimit(1).fixedSize()
                    .padding(.trailing, PaneCell.pad)
                    .transition(.asymmetric(insertion: .opacity.animation(Motion.fade.delay(Motion.Fade.duration)), removal: .opacity))
            } else if ended {
                EndedNote().font(Typography.caption).lineLimit(1).fixedSize()
                .padding(.trailing, PaneCell.pad)
                .transition(.opacity)
            }
            if let tier { tier.frame(minWidth: PaneCell.side, minHeight: PaneCell.side) }
        }
        .animation(Motion.fade, value: ended)
        .animation(Motion.glide ?? Motion.fade, value: done)
        #if os(macOS)
        // 分支换了（终端里切走、Agent 开了 worktree）跟着会话的状态变化重读。看着的时候换了，整颗胶囊一起动（显式的动画事务：
        // 只让这几样记号自己动的话，胶囊的框与它右边的钮是跳过去的）；头一次读到时这一块还在淡入，直接到位，不让右边的小人从还在显影的分支名上滑过去
        .task(id: GitRead(session: session.sessionID, since: session.stateSince)) {
            let head: GitHead? = if let directory = try? await workspace.workingDirectory(of: session) { await GitHead.read(directory) } else { nil }
            let shown = GitHeads.shared.known[session.sessionID]
            guard head != shown else { return }
            withAnimation(shown == nil ? nil : Motion.glide) { GitHeads.shared.known[session.sessionID] = head }
        }
        #endif
    }

    #if os(macOS)
    private struct GitRead: Equatable {
        let session: String
        let since: Date
    }

    /// 工作目录在哪个分支，是 worktree 的跟着写明。
    private func branch(_ head: GitHead) -> some View {
        CappedWidth(cap: Self.branchWidth) {
            HStack(spacing: Spacing.tight) {
                Image(.branch).readerHidden(true)
                Text(Dotted(head.branch, head.worktree ? "worktree" : nil)).lineLimit(1).truncationMode(.middle)
            }
        }
        .font(Typography.caption).foregroundStyle(palette.ink3)
        .padding(.trailing, PaneCell.pad)
        .accessibilityElement(children: .combine)
    }

    private static let branchWidth: CGFloat = 200
    #endif
}
