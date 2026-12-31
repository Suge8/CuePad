import CueStore
import SwiftUI

extension SessionPageBody {
    /// 对话与底下的输入框。还没有对话时输入框里是写好没发的那句（`TaskLetter`），发出去它离了手挂在框上（`DropTray`）；
    /// 有了对话框换成 `SessionDock`，那一颗接着挂着，读到了落进对话。
    func reply(_ session: SessionState?, _ digest: SessionDigest?, _ chat: ChatDerived.Facts) -> some View {
        FloatingReply {
            self.chat(session, digest, chat).changeSwell(digest?.task?.id).opacity(opened?.overcast == true ? 0 : 1)
        } reply: {
            VStack(spacing: 0) {
                #if os(iOS)
                DockedCard(workspace.ideaDock.flatMap { $0.session == id ? $0 : nil }) { IdeaDockCard(dock: $0) }
                #endif
                DropTray(
                    drops: session.map { drops($0, digest, chat) } ?? draft?.drops(in: workspace) ?? [],
                    box: session.map { services.settings.replyDraftBinding(for: $0.id) } ?? .constant(ComposerDraft()), look: .session, session: session.map(MessageSession.init)
                ) {
                    if let session {
                        if secondary {
                            SessionDock(session: session, digest: digest, chat: chat, finished: finished(session, digest) != nil, revealNote: { reveal($0.entry, work: $0.preview, in: chat) },
                                        go: { workspace.openSession($0.id, sessionID: $0.sessionID, in: column) }) { follow.sent() }
                        } else {
                            Color.clear.frame(height: TaskLetter.shut)
                        }
                    } else if let draft {
                        if draft.closed { ClosedReply(draft: draft) } else { TaskLetter(draft: draft) }
                    }
                }
                #if os(iOS)
                .modifier(CompactAway(follow: $follow))
                #endif
            }
            .animation(Motion.fade, value: session?.question)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    /// 离了手、它还没读到的几句。
    private func drops(_ session: SessionState, _ digest: SessionDigest?, _ chat: ChatDerived.Facts) -> [SpokenDrop] {
        let known = Set((digest?.spoken ?? []).map(\.id)).union((digest?.messages ?? []).compactMap(\.deliveryID))
        let stored = chat.drops.compactMap { SpokenDrop(.request($0), at: services.speech, session: session) }
        return workspace.launching.drops(stored, to: SendingTarget(session), besides: known)
    }

    /// 停下来留给他的，那段回答里等他定的那一句：同外层那句出自同一处（`AwaitedLine`）。
    private func ask(_ session: SessionState?, _ digest: SessionDigest?) -> String? {
        guard let session, workspace.shownOnPage(session, delivery: digest?.delivery).status == .awaitsReply, case .reply(_, let asked) = session.awaited else { return nil }
        return asked
    }

    /// 读到库再整段出现：对话从空变满不算"新内容"，不逐条淡入。读到前也排一个真的视图：这一页的 `.task` 与读库的 `.observing` 要等视图出现才启动。
    private func chat(_ session: SessionState?, _ digest: SessionDigest?, _ chat: ChatDerived.Facts) -> some View {
        Group {
            if let draft {
                if draft.closed, let facts = draft.facts, let finish = facts.finish {
                    // 接着说了，这几句随那一颗水滴一起走
                    ClosedTask(card: facts.card, finish: finish, shots: facts.shots).transition(.asymmetric(insertion: .identity, removal: .opacity.animation(Motion.fade)))
                } else {
                    Color.clear
                }
            } else if known != nil, let digest {
                if let session {
                    #if os(macOS)
                    SessionChat(session: session, digest: digest, readingWidth: Spacing.reading, inset: Spacing.page, chat: chat, follow: $follow,
                                slot: route.sessionID.flatMap { services.bridge.slot(sessionID: $0) })
                        .id(chat.tidied)
                        .replyNotes(session: session.id, messages: digest.messages)
                    #else
                    SessionChat(session: session, digest: digest, readingWidth: Spacing.reading, inset: Spacing.page, chat: chat, follow: $follow)
                        .id(chat.tidied)
                        .replyNotes(session: session.id, messages: digest.messages)
                    #endif
                } else {
                    EmptyState(mascot: .search, title: "找不到这个会话", message: "这个会话在 Mac 上的文件可能已删除")
                        .padding(.horizontal, Spacing.page)
                        .frame(maxHeight: .infinity)
                }
            } else {
                Color.clear
            }
        }
        .environment(\.chatAsk, ask(session, digest))
        .environment(\.chatLooked, seeing)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#if os(iOS)
private struct CompactAway: ViewModifier {
    @Binding var follow: ChatFollow

    func body(content: Content) -> some View { content.environment(\.replyCompact, !follow.atNewest) }
}
#endif
