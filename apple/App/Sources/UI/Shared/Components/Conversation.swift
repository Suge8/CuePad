import CueStore
import SwiftUI
#if os(macOS)
import CueBridge
#endif


struct Conversation: View, Equatable {
    let session: SessionState
    let items: [ChatEntry]
    let rounds: RoundEnds
    let messages: [ChatMessage]
    let window: ChatWindow
    var fetching = false
    #if os(macOS)
    var slot: Bridge.Slot?
    #endif
    @Environment(\.chatHighlight) private var highlight
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @ScaledMetric(relativeTo: .footnote) private var noticeText = ComposerMetrics.noticeTextHeight
    @State private var opened: PreviewOpening?
    @State private var roundFolds = RoundFolds()
    @State private var reveals = RevealLedger()

    var body: some View {
        let all = items
        let notes = services.settings.replyNotes(for: session.id)
        let newest = all.last { $0.role == .pi }?.id, last = all.last?.id, resting = resting
        ChatStack(spacing: Self.spacing) {
            if fetching {
                Label("正在从 Mac 取对话…", icon: .fetching).font(Typography.meta).foregroundStyle(palette.ink3).frame(maxWidth: .infinity)
            }
            if all.allSatisfy(\.role.isOutgoing), let prompt = session.pendingPrompt ?? session.lastPrompt { RecapPreview(session: session, prompt: prompt) }
            ChatSegments(items: all, window: window, size: Self.segment, arrivesLate: \.arrivesLate) { items in
                ChatSegment(
                    items: Array(items), session: session, highlight: highlight, newest: newest, notes: notes, swapsInPlace: swapsInPlace, opened: $opened
                ) { rounds.bar(under: $0, resting: resting, last: last) }
                    .equatable()
            }
            ending
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.roundFolds, roundFolds)
        .reveals(reveals, newest: newest)
        #if os(iOS)
        .environment(\.inlineTextSelection, false)
        #endif
        .previewPresenter($opened, reply: .session(session))
        .debugOpensPreview(in: items, session: session, $opened) { [workspace] in workspace.quote($0, in: $1, of: session) }
    }

    nonisolated static func == (a: Self, b: Self) -> Bool {
        var same = a.session == b.session && a.items == b.items && a.messages == b.messages && a.window == b.window && a.fetching == b.fetching
        #if os(macOS)
        same = same && a.slot === b.slot
        #endif
        return same
    }

    static var spacing: CGFloat { Spacing.block }
    static let firstWindow = 4, segment = 5
    static let paging = ChatPaging.fixed(first: firstWindow, step: segment)

    /// 最末那一轮收尾了：没有角色在跑（`FigureLive`），也没停在等你回答的半路上
    private var resting: Bool { FigureLive(session: session) == nil && session.runtimeState != .known(.waitingForUser) }

    private var swapsInPlace: Bool {
        #if os(macOS)
        slot != nil
        #else
        false
        #endif
    }

    @ViewBuilder private var ending: some View {
        #if os(macOS)
        if let slot {
            SessionDraft(slot: slot, session: session, messages: messages, floating: floating, taken: taken)
        } else if session.state == .known(.interrupted), let cutOff = services.bridge.cutOff(sessionID: session.sessionID)?.draft {
            LiveRound(session: session, messages: messages, draft: cutOff.text, figure: nil, handoff: FigureHandoff(reply: nil), floating: floating, taken: taken)
        } else {
            liveRound
        }
        #else
        liveRound
        #endif
    }

    private var taken: CGFloat { rounds.latest != nil && rounds.latest == items.last?.id ? MessageBar.taken : 0 }
    private var floating: CGFloat { ComposerMetrics.noticeClearance(textHeight: noticeText) }

    private var liveRound: some View {
        LiveRound(
            session: session, messages: messages, figure: FigureLive(session: session), handoff: FigureHandoff(reply: Chat.answer(in: messages)?.at), floating: floating,
            taken: taken)
    }
}


#if os(macOS)
/// Mac 上开着的会话：正在说的那句逐字接在过程后面，说完（转去调工具）也留在原处，直到它落进过程或回答，没有一下空白。
/// 说着的时候与回答已落进对话、这一轮还没收尾时，角色先让开。被停下的那一轮落成的那条不是这一轮的回答（`Chat.answer`）：
/// 那句已经在对话里、不再摆，角色留着
struct SessionDraft: View {
    let slot: Bridge.Slot
    let session: SessionState
    let messages: [ChatMessage]
    let floating: CGFloat
    let taken: CGFloat

    var body: some View {
        let draft = slot.draft, newestReply = messages.last { $0.role == .known(.pi) }
        let landed = draft?.landed(newestReply: newestReply?.at, record: newestReply?.id) ?? false
        let answer = Chat.answer(in: messages)
        let answered = landed && answer?.id == newestReply?.id
        let said = session.pendingTools?.lastSaid
        let inProcess = draft.map { draft in said.map { draft.landed(newestReply: $0.at, record: $0.record) } ?? false } ?? false
        let running = session.runtimeState.known?.isTurnRunning == true
        let shown = draft.flatMap { !landed && !inProcess && (slot.speaking || running) ? $0 : nil }
        let speaking = slot.speaking && shown != nil
        LiveRound(
            session: session, messages: messages, draft: shown?.text, speaking: speaking, swapsInPlace: true,
            figure: speaking || answered && running ? nil : FigureLive(session: session), handoff: FigureHandoff(reply: answer?.at, speaking: speaking), floating: floating, taken: taken)
    }
}
#endif


private struct ChatSegment: View, Equatable {
    let items: [ChatEntry]
    let session: SessionState
    let highlight: UUID?
    let newest: UUID?
    let notes: [ReplyNote]
    let bars: [UUID: BarReveal]
    let swapsInPlace: Bool
    @Binding var opened: PreviewOpening?
    @Environment(AppServices.self) private var services
    @Environment(Workspace.self) private var workspace

    init(
        items: [ChatEntry], session: SessionState, highlight: UUID?, newest: UUID?, notes: [ReplyNote], swapsInPlace: Bool, opened: Binding<PreviewOpening?>,
        bar: (UUID) -> BarReveal?
    ) {
        self.items = items
        self.session = session
        self.swapsInPlace = swapsInPlace
        self.highlight = highlight.flatMap { id in items.contains { $0.id == id } ? id : nil }
        self.newest = newest.flatMap { id in items.contains { $0.id == id } ? id : nil }
        self.notes = notes.filter { note in items.contains { $0.id == note.entry } }
        bars = Dictionary(uniqueKeysWithValues: items.compactMap { item in bar(item.id).map { (item.id, $0) } })
        _opened = opened
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.items == rhs.items && lhs.highlight == rhs.highlight && lhs.newest == rhs.newest && lhs.notes == rhs.notes && lhs.bars == rhs.bars && lhs.swapsInPlace == rhs.swapsInPlace
            && lhs.session.id == rhs.session.id && lhs.session.projectID == rhs.session.projectID
    }

    private static var turnGap: CGFloat { Spacing.block }

    var body: some View {
        ChatRows(ids: items.map(\.id), spacing: Conversation.spacing) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                row(item, last: !(items.indices.contains(index + 1) && items[index + 1].role.isOutgoing)).benchSpot(item.id)
            }
        }
    }

    @ViewBuilder private func row(_ entry: ChatEntry, last: Bool) -> some View {
        if case .trace(let earlier) = entry.role {
            TraceLine(id: entry.id, earlier: earlier) { block($0, last: false) }
        } else {
            block(entry, last: last)
        }
    }

    @ViewBuilder private func block(_ entry: ChatEntry, last: Bool) -> some View {
        switch entry.role {
        case .trace: EmptyView()
        case .user:
            UserBubble(
                stored: entry.text, look: .session, highlighted: entry.id == highlight, fromCue: entry.fromCue, caller: entry.caller, fadesIn: entry.arrivesLate,
                said: entry.replaces, actions: MessageActions(text: SkillCall.shown(entry.text), kind: .mine, session: MessageSession(session))
            )
                .padding(.top, Self.turnGap)
        case .outgoing(let request):
            outgoing(request, caller: entry.caller, marksTransit: last).padding(.top, Self.turnGap)
        case .answer:
            AnswerBubble(
                answer: entry.text, quote: entry.question.map { BubbleQuote(text: $0) }, look: .session, highlighted: entry.id == highlight,
                actions: MessageActions(text: entry.text, kind: .mine, session: MessageSession(session)))
        case .pi:
            ReplyBlock(
                id: entry.id, text: entry.text, took: entry.took.map(SessionClock.duration), tools: entry.tools?.value, session: session, notes: notes.filter { $0.entry == entry.id },
                newest: entry.id == newest, bar: bars[entry.id], fadesIn: !swapsInPlace)
        case .call(let call): HelperCard(call: call)
        case .notice(let notice) where notice.changesContext:
            ContextBoundary(title: notice.label, highlighted: entry.id == highlight)
        case .notice(let notice):
            RoundEndNote(notice: notice)
        case .machine:
            MachineCards(text: entry.text)
        case .preview:
            PreviewBatch(previews: entry.previews, group: entry.id.uuidString, reply: { workspace.quote($0, in: entry.id, of: session) }) {
                opened = PreviewOpening(preview: $0, batch: entry.previews, group: entry.id.uuidString)
            }
        }
    }
}


extension ChatSegment {
    private func outgoing(_ request: DeliveryRequest, caller: ChatCaller?, marksTransit: Bool) -> some View {
        let session = session, said = Said.request(request), box = services.settings.replyDraftBinding(for: session.id)
        return SpeechBubble(said: said, box: box, session: session, fromCue: request.isFromCue, caller: caller, marksTransit: marksTransit, look: .session) { trip in
            MessageActions(
                text: request.content, kind: trip.unconfirmedReason == nil ? .outgoing(failed: trip.failure != nil) : .unconfirmed, session: MessageSession(session),
                resend: { workspace.resend(said, restoringInto: box) }, remove: { workspace.remove(said) })
        }
    }
}

private struct RoundEndNote: View {
    let notice: ChatNotice

    var body: some View {
        NoteLine(icon: notice == .declined ? .declined : notice == .unreadable ? .unknown : .endSession) { Text(verbatim: notice.label) }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .transition(.arrival)
    }
}

extension Conversation {
    struct FollowKey: Equatable {
        var messages: Int
        var previews: Int
        var outgoing: [Speech.Trip]
        var state: Open<WorkState>?
    }
}


/// 手机会话页头的第二行只写这一页归谁、是不是最新：哪个 Agent 在做、交给 Cue 到哪一档、睡了还是正在睡、还在不在同步。
/// Agent 此刻在做什么不写在这（发送中、运行工具、用了多久、几句没送到）：对话末尾的小人（`LiveRound`）、回复框、每句话旁的送达记号已经各说了一遍，
/// 页头又只在滚到最新时才出现（`ChatFollow.showsHeader`），正是那几处都看得见的时候。一轮收尾的那一下震动仍从这里发。
/// 叫来帮忙的会话，步骤那一格写的是哪一家（`TaskName`），Agent 记号已经写了，不写两遍。
struct SessionSubtitle: View {
    let session: SessionState
    var step: String?
    let delivery: DeliveryRequest?
    var tier: CueTier?
    var ending = false
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette

    private enum Fact: Hashable { case step(String), agent, handed(CueTier), ending, ended, syncing }

    private var facts: [Fact] {
        var facts: [Fact] = []
        if session.calledBy == nil, let step { facts.append(.step(step)) }
        if session.agentMark != nil { facts.append(.agent) }
        if let tier, tier != .yours { facts.append(.handed(tier)) }
        if ending { facts.append(.ending) } else if session.staysEnded(by: delivery, at: services.speech) { facts.append(.ended) }
        if services.syncing.showsCatchingUp(on: session.hostID) { facts.append(.syncing) }
        return facts
    }

    var body: some View {
        let facts = facts
        HStack(spacing: Spacing.tight) {
            ForEach(Array(facts.enumerated()), id: \.element) { index, fact in
                if index > 0 { Dot().foregroundStyle(palette.ink3) }
                switch fact {
                case .step(let step): Text(verbatim: step).foregroundStyle(palette.ink2)
                case .agent: AgentMark(session: session, font: Self.font)
                case .handed(let tier): Text("\(Image(Icon.cue)) \(Text(verbatim: String(localized: tier.title(workspace.cue.name))))").foregroundStyle(palette.signature)
                case .ending: Text("正在休眠…").foregroundStyle(palette.ink3)
                case .ended: EndedNote()
                case .syncing: SyncingLabel()
                }
            }
        }
        .font(Self.font).lineLimit(1)
        .relaySpot(session: session.sessionID)
        .feelsTurnEnd(workspace.shownOnPage(session, delivery: delivery).status)
        .animation(Motion.fade, value: facts)
    }

    private static let font = Typography.toolbarSubtitle
}

struct EndedNote: View {
    @Environment(\.palette) private var palette

    var body: some View {
        let shown = SessionShown(status: .ended)
        HStack(spacing: Spacing.tight) {
            StateDot(shown: shown, side: 10)
            Text(shown.label).foregroundStyle(shown.labelTint(palette))
        }
    }
}

struct SessionShownLabel: View {
    let shown: SessionShown
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: Spacing.tight) {
            #if os(iOS)
            StateDot(shown: shown, side: 10)
            #endif
            Text(shown.label).emphasis(shown.needsYou ? .bold : nil).foregroundStyle(shown.labelTint(palette))
                .contentTransition(.opacity)
                .animation(Motion.fade, value: shown)
        }
        .feelsTurnEnd(shown.status)
    }
}

extension View {
    /// 一轮收尾的那一下震动：停下等你、出错、做完各一种。
    func feelsTurnEnd(_ status: SessionShown.Status) -> some View {
        sensoryFeedback(trigger: status) { old, new in
            guard case .working = old else { return nil }
            return switch new {
            case .asking, .cueAsking, .awaitsReply: .warning
            case .failed, .delivery(.failed): .error
            case .idle, .unread, .resting, .ended: .impact(flexibility: .soft, intensity: 0.6)
            default: nil
            }
        }
    }
}


struct QuestionDock: View {
    let session: SessionState
    /// 这一页最近答掉的那一问（`WaitAnswer`）：页（`SessionDock`）记着，一轮做完、他自己说了话就清掉
    @Binding var answered: String?
    /// 卡上选好、还没发出的（`SessionDock.picks`）
    let picks: [String]
    let pick: (Question, [String]) -> Void
    let submit: () -> Void

    var body: some View {
        DockedCard(session.state == .known(.waitingForUser) ? session : nil, gap: 0) { asked in
            if let question = asked.answerableQuestion {
                WaitAnswer(session: asked, question: question, answered: $answered, picks: Binding(get: { picks }, set: { pick(question, $0) }), submit: submit).id(question.promptID)
            } else {
                ScrollCap { ScrollView { AskHeading(text: asked.question?.displayText ?? asked.detail ?? "") }.scrollBounceBehavior(.basedOnSize) }
            }
        }
    }
}
