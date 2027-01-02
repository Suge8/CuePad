import CueStore
import SwiftUI

extension SessionPageBody {
    /// 宽屏这一块顶上的胶囊。还没有对话时写项目与「未开始」；有了对话是同一颗在换宽、里面的字在换。
    @ViewBuilder func paneHead(_ session: SessionState?, _ digest: SessionDigest?, _ name: TaskName) -> some View {
        let close = workspace.isSplit ? { workspace.closeColumn(column) } : nil, facts = draft?.facts
        if session != nil || facts != nil {
            let menu = Group {
                if let session { self.menu(session, digest) } else if let facts { TaskDraftMenu(card: facts.card) }
            }
            PaneHead {
                PaneTitle(
                    crumb: session.flatMap { _ in .init(digest?.project, in: workspace) }, title: title(session, name), step: name.step, nth: digest?.steps?.nth, handle: .session(route), close: close,
                    menu: { menu },
                    marks: {
                        if let session {
                            SessionPaneMarks(session: session, ended: session.staysEnded(by: digest?.delivery, at: services.speech), done: finished(session, digest), tier: digest?.tier.map { CueTierButton(sessionID: session.sessionID, tier: $0) })
                        } else if let draft {
                            TaskStage(draft: draft, font: Typography.caption).fixedSize().padding(.trailing, PaneCell.pad)
                        }
                    },
                    tools: { SideTool(session: route, previews: digest?.previews ?? [], follow: $follow) })
            }
            .contextMenu { menu }
            .animation(Motion.glide, value: id)
        } else if known != nil, workspace.isSplit {
            PaneHead { PaneTitle(title: String(localized: "会话"), handle: .session(route), close: close) }
        }
    }

    /// 还没有对话时写项目：是哪件，输入框里头一段写着。
    private func title(_ session: SessionState?, _ name: TaskName) -> String {
        session == nil ? draft?.facts?.project?.shownName ?? name.title : name.title
    }

    /// 宽屏的胶囊里名字前面就是项目（`PaneCrumb`），菜单不再写一遍。
    func menu(_ session: SessionState, _ digest: SessionDigest?, tier: CueTier? = nil) -> SessionMenuItems.Linked {
        let place = workspace.layout == .wide && digest?.project != nil ? nil : SessionPlace.menuTitle(of: session, project: digest?.project)
        return SessionMenuItems.Linked(items: SessionMenuItems(session: session, place: place, steps: digest?.steps, pin: digest?.task, tier: tier), link: link)
    }

    /// 它那件事做完了，也没在接着做：是哪件。
    func finished(_ session: SessionState, _ digest: SessionDigest?) -> UUID? {
        guard let task = digest?.task, task.isDone, !session.runtimeState.isWorking else { return nil }
        return task.id
    }

    #if os(iOS)
    /// 手机的页头。
    func narrowHead(_ session: SessionState?, _ digest: SessionDigest?, _ name: TaskName) -> some ViewModifier {
        SessionHeader(
            follow: $follow, title: title(session, name),
            menu: Group { if let session { menu(session, digest, tier: digest?.tier) } else if let card = draft?.facts?.card { TaskDraftMenu(card: card) } },
            detail: Group {
                if let session {
                    let ending = MacDelivery.endProgress(digest?.deliveries ?? [], at: services.speech)?.inTransit == true
                    SessionSubtitle(session: session, step: name.step, nth: digest?.steps?.nth, delivery: digest?.delivery, tier: digest?.tier, ending: ending, done: finished(session, digest))
                } else if let draft, draft.facts != nil {
                    TaskStage(draft: draft)
                }
            },
            opens: session != nil || draft?.facts != nil,
            trailing: SideTool(session: route, previews: digest?.previews ?? [], follow: $follow).matchedTransitionSource(id: id, in: zoom))
    }
    #endif
}

#if os(iOS)
/// 修饰器重算时它包着的内容不跟着重算：跟随在滚动的每次起止、越线时都变，只让这一层读它。
private struct SessionHeader<Items: View, Detail: View, Trailing: View>: ViewModifier {
    @Binding var follow: ChatFollow
    let title: String
    let menu: Items
    let detail: Detail
    /// 读到了，菜单与第二行才有得写
    let opens: Bool
    let trailing: Trailing

    func body(content: Content) -> some View {
        content.floatingHeader(.verbatim(title), hidden: !follow.showsHeader, reveal: { follow.reveal() }) {
            if opens { menu }
        } detail: {
            if opens { detail }
        } trailing: {
            trailing
        }
    }
}
#endif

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
