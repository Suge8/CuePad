import CueStore
import SwiftUI

struct SessionDock: View {
    let session: SessionState
    let digest: SessionDigest?
    let chat: ChatDerived.Facts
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
    /// 能选几项的那一问里选好的几项：点的是上面卡里的钮，跟着回复框里写的一起发。换了一问就清。
    @State private var picks: [String] = []
    /// 在卡上按了回车：叫回复框发（`ReplyBar`），每按一次加一
    @State private var submits = 0
    /// 它在等他时他答过了：它不再等他之后，回复框上出下一件（`NextWait`），到它这一轮歇下、有了新的话要看为止
    @State private var handled = false

    private var resting: Bool { !session.runtimeState.isWorking && session.runtimeState != .known(.waitingForUser) }

    var body: some View {
        let deliveries = digest?.deliveries ?? [], messages = digest?.messages ?? [], speech = services.speech
        let endIssue = MacDelivery.endProgress(deliveries, at: speech), config = digest?.config(at: speech)
        VStack(spacing: 0) {
            QuestionDock(session: session, answered: $answered, picks: $picks) { submits += 1 }
            FailureDock(session: session, delivery: digest?.delivery, catalog: digest?.catalog, config: config)
            DockedCard(endIssue?.unconfirmedReason) { reason in
                Callout(.unknown, text: String(localized: "休眠结果尚未确认：\(reason)"), docked: true) { recoverEnd }
            }
            DockedCard(endIssue?.failure?.text) { failure in
                Callout(.failed(.other), text: String(localized: "没能休眠：\(failure)"), docked: true) { recoverEnd }
            }
            DockedCard(handled ? NextWait.after(session, in: workspace) : nil) { next in
                NextWaitCard(item: next) {
                    handled = false
                    go(next.session)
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
                    picks: services.hasAnswered(session) ? [] : picks, submits: submits,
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
            }
        }
        .onChange(of: answered) { if answered != nil { handled = true } }
        .onChange(of: session.answerableQuestion?.promptID) { picks = [] }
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
