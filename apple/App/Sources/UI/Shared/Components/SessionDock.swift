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

    private func asking(_ question: Question) -> Asking {
        Asking(session: session, question: question, request: digest?.deliveries.answering(question), workspace: workspace)
    }

    var body: some View {
        let deliveries = digest?.deliveries ?? [], messages = digest?.messages ?? [], speech = services.speech
        let waits = session.state == .known(.waitingForUser), ask = session.answerableQuestion.map { asking($0).state }
        let endIssue = MacDelivery.endProgress(deliveries, at: speech), config = digest?.config(at: speech)
        VStack(spacing: 0) {
            FailureDock(session: session, delivery: digest?.delivery, catalog: digest?.catalog, config: config)
            DockedCard(endIssue?.unconfirmedReason) { reason in
                Callout(.unknown, text: String(localized: "休眠结果尚未确认：\(reason)")) { recoverEnd }
            }
            DockedCard(endIssue?.failure?.text) { failure in
                Callout(.failed(.other), text: String(localized: "没能休眠：\(failure)")) { recoverEnd }
            }
            DockedCard(handled && !resting || closed ? NextWait.after(session, in: workspace) : nil) { next in
                NextWaitCard(item: next) {
                    (handled, closed) = (false, false)
                    go(next.session)
                }
            }
            VStack(spacing: 0) {
                DockedCard(waits ? session : nil, gap: 0) { asked in
                    if let question = asked.answerableQuestion {
                        WaitAnswer(
                            session: asked, question: question, ask: asking(question).state, follows: answered != nil && answered != question.promptID,
                            pick: { asking(question).pick($0) },
                            answer: {
                                answered = question.promptID
                                asking(question).tap($0)
                            },
                            submit: { submits += 1 }
                        ).id(question.promptID)
                    } else {
                        AskScroll { AskHeading(text: asked.question?.displayText ?? asked.detail ?? "") }
                    }
                }
                if let digest, digest.session == nil {
                    Text(verbatim: String(localized: "这个会话已经不在了，发不到它")).font(Typography.meta).foregroundStyle(palette.ink3)
                } else {
                    ReplyBar(
                        session: ReplyFacts(session, title: digest?.name(at: speech)?.title ?? session.title, at: speech), config: config, catalog: digest?.catalog, agents: digest?.agents ?? [],
                        stopping: MacDelivery.stopping(session, deliveries: deliveries, at: speech),
                        commandProgress: MacDelivery.commandProgress(deliveries, messages: messages, at: speech),
                        sending: chat.sending,
                        picks: ask?.answered == true ? [] : ask?.picks ?? [], picksGoing: ask.map { $0.answered && !$0.picks.isEmpty } ?? false, submits: submits,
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
                    .padding(.horizontal, waits ? AskMetrics.text - Spacing.block : 0)
                }
            }
            .modifier(AskPaper(asking: waits))
        }
        .onChange(of: answered) { if answered != nil { handled = true } }
        .onChange(of: finished) { closed = finished }
        .onChange(of: resting) { if resting { (answered, handled) = (nil, false) } }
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
