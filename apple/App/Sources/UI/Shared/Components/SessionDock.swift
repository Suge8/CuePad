import CueStore
import SwiftUI

struct SessionDock: View {
    let session: SessionState
    let digest: SessionDigest?
    let chat: ChatDerived.Facts
    /// 它那件事做完了
    let finished: Bool
    var revealNote: (ReplyNote) -> Void = { _ in }
    let go: (SessionState) -> Void
    let sent: () -> Void
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    /// 这一页最近答掉的那一问：顶替它冒出来的下一问不自己接数字键（`WaitAnswer`）。回复框里写字作答的也算；
    /// 只在他自己说了话、会话歇下时清（别处开新的一轮前会话先歇下）。两条批准之间 Agent 常跑一下工具，不按"离开等回答"清；
    /// 也不按开工时刻（`turnStartedAt`）清：Pi 的开工时刻是模型每一回的，一轮里调完工具再请求一次就变，清了连按的口子又开了
    @State private var answered: String?
    /// 在卡上按了回车：叫回复框发（`ReplyBar`），每按一次加一
    @State private var submits = 0
    /// 它在等他时他答过了：它不再等他之后，回复框上出下一件（`NextWait`），到它这一轮歇下、有了新的话要看为止
    @State private var handled = false
    /// 开着这一页时它那件事做完了：也出下一件，到这件事重开为止
    @State private var closed = false

    private var resting: Bool { !session.runtimeState.isWorking && session.state != .known(.waitingForUser) }

    private func ask(_ question: Question) -> AskState {
        AskState(
            question, request: digest?.deliveries.last { $0.answer?.promptID == question.promptID }, flying: workspace.launching.answer(to: question),
            picked: services.settings.draftAnswer(for: session.id).picked, at: services.speech)
    }

    private func pick(_ question: Question, _ picks: [String]) {
        let said = question.choices.filter { picks.contains($0.pick) }.map(\.label).formatted(.list(type: .and, width: .narrow))
        services.settings.pick(DraftAnswer.Picked(prompt: question.promptID, picks: picks, said: said), for: session.id)
    }

    /// 点一下就答：先当选好的记下，发不出去（它的 Mac 刚睡着）时还留着。
    private func tap(_ question: Question, _ value: AnswerValue) {
        answered = question.promptID
        pick(question, [value.pick])
        workspace.answer(SessionAddress(session), Workspace.Answering(question: question, picks: [value.pick], tapped: true), from: services.settings.replyDraftBinding(for: session.id))
        sent()
    }

    var body: some View {
        let deliveries = digest?.deliveries ?? [], messages = digest?.messages ?? [], speech = services.speech
        let asking = session.state == .known(.waitingForUser), ask = session.answerableQuestion.map(ask)
        let endIssue = MacDelivery.endProgress(deliveries, at: speech), config = digest?.config(at: speech)
        DropTray(drops: drops, box: services.settings.replyDraftBinding(for: session.id), look: .session, session: MessageSession(session)) {
            VStack(spacing: 0) {
                FailureDock(session: session, delivery: digest?.delivery, catalog: digest?.catalog, config: config)
                DockedCard(endIssue?.unconfirmedReason) { reason in
                    Callout(.unknown, text: String(localized: "休眠结果尚未确认：\(reason)")) { recoverEnd }
                }
                DockedCard(endIssue?.failure?.text) { failure in
                    Callout(.failed(.other), text: String(localized: "休眠失败：\(failure)")) { recoverEnd }
                }
                DockedCard(handled && !resting || closed ? NextWait.after(session, in: workspace) : nil) { next in
                    NextWaitCard(item: next) {
                        (handled, closed) = (false, false)
                        go(next.session)
                    }
                }
                VStack(spacing: 0) {
                    DockedCard(asking ? session : nil, gap: 0) { asked in
                        if let question = asked.answerableQuestion {
                            WaitAnswer(
                                session: asked, question: question, ask: self.ask(question), follows: answered != nil && answered != question.promptID,
                                pick: { pick(question, $0) }, answer: { tap(question, $0) }, submit: { submits += 1 }
                            ).id(question.promptID)
                        } else {
                            AskScroll { AskHeading(text: asked.question?.displayText ?? asked.detail ?? "") }
                        }
                    }
                    if let digest, digest.session == nil {
                        Text(verbatim: String(localized: "会话已不存在，无法发送")).font(Typography.meta).foregroundStyle(palette.ink3)
                    } else {
                        ReplyBar(
                            session: ReplyFacts(session, title: digest?.name(at: speech)?.title ?? session.title, at: speech), config: config, catalog: digest?.catalog, agents: digest?.agents ?? [],
                            stopping: MacDelivery.stopping(session, deliveries: deliveries, at: speech),
                            commandProgress: MacDelivery.commandProgress(deliveries, messages: messages, at: speech),
                            picks: ask?.answered == true ? [] : ask?.picks ?? [], submits: submits,
                            recall: chat.lastSaid,
                            previews: digest?.previews ?? [],
                            cache: messages.last { $0.role == .known(.pi) }?.tools?.cache,
                            revealNote: revealNote,
                            sent: {
                                answered = session.answerableQuestion?.promptID
                                handled = NextWait.waits(session, in: workspace)
                                sent()
                            })
                        .equatable()
                        .padding(.horizontal, asking ? AskMetrics.text - Spacing.block : 0)
                    }
                }
                .modifier(AskPaper(asking: asking))
            }
            #if os(macOS)
            .replyTray()
            #endif
        }
        .onChange(of: answered) { if answered != nil { handled = true } }
        .onChange(of: finished) { closed = finished }
        .onChange(of: resting) { if resting { (answered, handled) = (nil, false) } }
    }

    private var drops: [SpokenDrop] {
        let known = Set((digest?.deliveries ?? []).map(\.id)).union((digest?.messages ?? []).compactMap(\.deliveryID))
        let stored = chat.drops.compactMap { SpokenDrop(.request($0), at: services.speech, session: session) }
        return workspace.launching.drops(stored, to: SendingTarget(session), besides: known)
    }

    private var recoverEnd: some View {
        Group {
            if let action = SessionActions.sleep(session, ending: false, recovering: true, in: workspace) {
                Button(action.title, icon: action.icon, action: action.run)
                    .buttonStyle(ControlButtonStyle(kind: .secondary))
            }
        }
    }
}

extension View {
    func requestsTranscript(_ digest: SessionDigest?) -> some View { modifier(TranscriptRequest(digest: digest)) }
}

private struct TranscriptRequest: ViewModifier {
    let digest: SessionDigest?
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @State private var asked = false

    func body(content: Content) -> some View {
        content.onChange(of: digest, initial: true) {
            guard !asked, let digest, let session = digest.session, services.syncing.reachesHost,
                  Chat.needsTranscript(session, messages: digest.messages) else { return }
            asked = true
            workspace.attempt { _ = try await services.requestTranscript(of: session) }
        }
    }
}
