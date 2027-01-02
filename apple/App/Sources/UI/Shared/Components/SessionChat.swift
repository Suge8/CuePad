import CueStore
import SwiftUI
#if os(macOS)
import CueBridge
#endif

struct SessionChat: View {
    let session: SessionState
    let digest: SessionDigest
    let readingWidth: CGFloat
    let inset: CGFloat
    let chat: ChatDerived.Facts
    @Binding var follow: ChatFollow
    #if os(macOS)
    var slot: Bridge.Slot?
    #endif
    @Environment(AppServices.self) private var services

    var body: some View {
        let items = chat.items
        ChatColumn(
            followKey: Conversation.FollowKey(messages: digest.messages.count, previews: digest.previews.count, outgoing: chat.trips, state: session.state),
            readingWidth: readingWidth, inset: inset, follow: $follow, place: .session(session.id), mine: chat.mine, ids: items.map(\.id),
            paging: Conversation.paging(items, chat.rounds, figure: FigureLive(session: session) != nil),
            holding: services.syncing.isCatchingUp(on: session.hostID),
            start: start
        ) { window in
            conversation(window: window).equatable()
        }
        .environment(\.works, SessionWorks(session: session.id, digest.previews, in: digest.messages))
        .overlay {
            BlankChat(shown: items.isEmpty && !digest.spoken.contains { $0.mode.known?.landsAsMessage == true } && !session.hasStarted && session.state != .known(.ended)
                && session.pendingPrompt == nil && session.lastPrompt == nil, readingWidth: readingWidth, inset: inset)
        }
    }

    /// 从哪看起：最新那条回答，他之后又说了的没有（还挂在输入框上的也算说了）；停下来等他定时，是它刚说的那段。
    private var start: UUID? {
        if chat.round != nil { return session.runtimeState == .known(.waitingForUser) ? session.pendingTools?.lastSaid?.record : nil }
        guard let latest = chat.items.last(where: { $0.id == chat.rounds.latest }), let at = latest.at, !chat.drops.contains(where: { $0.createdAt > at }) else { return nil }
        return latest.id
    }

    private var cause: FigureCause {
        FigureCause(hanging: chat.drops.contains { $0.id == session.turnOpener?.delivery }, read: chat.mine)
    }

    private func conversation(window: ChatWindow) -> Conversation {
        var conversation = Conversation(
            session: session, items: chat.items, round: chat.round, rounds: chat.rounds, messages: digest.messages, cause: cause, opening: digest.opening != nil, window: window,
            fetching: digest.fetchingTranscript(at: services.speech))
        #if os(macOS)
        conversation.slot = slot
        #endif
        return conversation
    }
}
