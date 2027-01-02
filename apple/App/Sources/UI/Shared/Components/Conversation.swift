import CueStore
import SwiftUI
#if os(macOS)
import CueBridge
#endif


struct Conversation: View, Equatable {
    let session: SessionState
    let items: [ChatEntry]
    /// 在跑的那一轮，它的过程排在 `items` 末尾
    let round: UUID?
    let rounds: RoundEnds
    let messages: [ChatMessage]
    let cause: FigureCause
    /// 开场的那句还摆在输入框上（`DropTray`）
    let opening: Bool
    let window: ChatWindow
    var fetching = false
    #if os(macOS)
    var slot: Bridge.Slot?
    #endif
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @Environment(\.sendPath) private var path
    @ScaledMetric(relativeTo: .footnote) private var noticeText = ComposerMetrics.noticeTextHeight
    @State private var opened: PreviewOpening?
    @State private var reveals = RevealLedger()

    var body: some View {
        let speaking = speaking, all = speaking ? quieted : items
        let notes = services.settings.replyNotes(for: session.id)
        let newest = all.last { $0.role == .pi }?.id, last = all.last?.id, resting = resting
        ChatStack(spacing: Self.spacing) {
            if fetching {
                Label("正在从 Mac 读取…", icon: .fetching).font(Typography.meta).foregroundStyle(palette.ink3).frame(maxWidth: .infinity)
            }
            if messages.isEmpty, !opening, let prompt = session.pendingPrompt ?? session.lastPrompt { RecapPreview(session: session, prompt: prompt) }
            ChatSegments(
                items: all, window: window, size: Self.segment, gap: \.gap,
                arrives: { path?.held($0.id) == true ? nil : $0.arrivesLate ? .arrival : $0.role.isBeat && !swapsInPlace ? .entry : nil }
            ) { items in
                ChatSegment(
                    items: Array(items), session: session, newest: newest, notes: notes, swapsInPlace: swapsInPlace
                ) { rounds.bar(under: $0, resting: resting, last: last) }
                    .equatable()
            }
            ending(speaking)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .reveals(reveals, newest: newest)
        #if os(iOS)
        .environment(\.inlineTextSelection, false)
        #endif
        .previewPresenter($opened, reply: .session(session))
        .debugOpensPreview(in: items, $opened) { [workspace] in workspace.quote($0, in: $1, of: session.id) }
    }

    nonisolated static func == (a: Self, b: Self) -> Bool {
        var same = a.session == b.session && a.items == b.items && a.round == b.round && a.messages == b.messages && a.cause == b.cause && a.opening == b.opening && a.window == b.window && a.fetching == b.fetching
        #if os(macOS)
        same = same && a.slot === b.slot
        #endif
        return same
    }

    static var spacing: CGFloat { Spacing.block }
    static let segment = 5

    /// `figure`：末尾站着角色
    static func paging(_ items: [ChatEntry], _ rounds: RoundEnds, figure: Bool) -> ChatPaging {
        .filling(step: segment, below: figure ? spacing + LiveFigure.side : 0) { index, width in
            let entry = items[index], bar = rounds.bar(under: entry.id, resting: false, last: nil) == nil ? 0 : MessageBar.taken
            return (entry.gap ?? spacing) + floor(entry, column: min(width, Spacing.reading) - 2 * Spacing.page) + bar
        }
    }

    private static func floor(_ entry: ChatEntry, column: CGFloat) -> CGFloat {
        switch entry.role {
        case .user, .outgoing, .answer:
            let padding = BubbleLook.session.padding, width = column * UserBubble.widthFraction - padding.leading - padding.trailing
            return (entry.role == .answer ? 0 : ChatSegment.turnGap) + padding.top
                + TextFloor.plain(entry.text, width: width, limit: UserBubble.foldedLines) + padding.bottom
        case .pi, .beat:
            let process = entry.round == nil && (entry.tools != nil || !entry.past.isEmpty) ? Note.lineHeight + Spacing.item : 0
            return process + TextFloor.markdown(entry.text, width: column, spacing: Typography.readingLineSpacing)
        case .notice, .machine, .call, .finished, .process: return 12
        }
    }

    /// 最末那一轮收尾了：没有角色在跑（`FigureLive`），也没停在等你回答的半路上
    private var resting: Bool { FigureLive(session: session) == nil && session.runtimeState != .known(.waitingForUser) }

    private var swapsInPlace: Bool {
        #if os(macOS)
        slot != nil
        #else
        false
        #endif
    }

    /// 末尾正摆着在说的那句：它才是最新的，与前面说过的隔开一档的是它
    private var quieted: [ChatEntry] {
        guard laid != nil, let last = items.indices.last else { return items }
        var quieted = items
        quieted[last].parted = false
        return quieted
    }

    /// 末尾摆不摆正在说的那句。说完了（转去调工具）也留在原处，直到它落进过程或回答，没有一下空白
    private var speaking: Bool {
        #if os(macOS)
        guard let slot else { return cutOff != nil }
        guard let saying = slot.saying, slot.speaking || session.runtimeState.known?.isTurnRunning == true else { return false }
        let newest = messages.last { $0.role == .known(.pi) }, said = session.pendingTools?.lastSaid
        return !saying.landed(newestReply: newest?.at, record: newest?.id) && !saying.landed(newestReply: said?.at, record: said?.record)
        #else
        false
        #endif
    }

    #if os(macOS)
    /// 做到一半进程没了：说了一半的那句
    private var cutOff: LiveDraft? { session.state == .known(.interrupted) ? services.bridge.cutOff(sessionID: session.sessionID)?.draft : nil }
    #endif

    @ViewBuilder private func ending(_ speaking: Bool) -> some View {
        #if os(macOS)
        if let slot {
            SessionDraft(slot: slot, shown: speaking, session: session, messages: messages, cause: cause, round: laid, parted: says, floating: floating, taken: taken)
        } else if let cutOff {
            LiveRound(session: session, round: laid, parted: says, draft: cutOff.text, figure: nil, handoff: FigureHandoff(reply: nil), cause: cause, floating: floating, taken: taken)
        } else {
            liveRound
        }
        #else
        liveRound
        #endif
    }

    /// 在跑的这一轮，过程已经有几条排在上面了的才有
    private var laid: UUID? { round.flatMap { items.last?.round == $0 ? $0 : nil } }
    /// 它说过话了
    private var says: Bool { laid != nil && items.last?.role.isBeat == true }
    private var taken: CGFloat { rounds.latest != nil && rounds.latest == items.last?.id ? MessageBar.taken : 0 }
    private var floating: CGFloat { ComposerMetrics.noticeClearance(textHeight: noticeText) }

    private var liveRound: some View {
        LiveRound(
            session: session, round: laid, parted: says, figure: FigureLive(session: session), handoff: FigureHandoff(reply: Chat.answer(in: messages)?.at), cause: cause, floating: floating,
            taken: taken)
    }
}


#if os(macOS)
/// Mac 上开着的会话：正在说的那句逐字接在过程后面（`Conversation.speaking`）。每来几个字只重算这里。
/// 说着的时候与回答已落进对话、这一轮还没收尾时，角色先让开。被停下的那一轮落成的那条不是这一轮的回答（`Chat.answer`）：
/// 那句已经在对话里、不再摆，角色留着
struct SessionDraft: View {
    let slot: Bridge.Slot
    let shown: Bool
    let session: SessionState
    let messages: [ChatMessage]
    let cause: FigureCause
    let round: UUID?
    let parted: Bool
    let floating: CGFloat
    let taken: CGFloat

    var body: some View {
        let answer = Chat.answer(in: messages), newest = messages.last { $0.role == .known(.pi) }
        let answered = answer?.id == newest?.id && slot.saying?.landed(newestReply: newest?.at, record: newest?.id) == true
        let speaking = slot.speaking && shown
        LiveRound(
            session: session, round: round, parted: parted, draft: shown ? slot.draft?.text : nil, speaking: speaking,
            figure: speaking || answered && session.runtimeState.known?.isTurnRunning == true ? nil : FigureLive(session: session), handoff: FigureHandoff(reply: answer?.at, speaking: speaking), cause: cause,
            floating: floating, taken: taken)
    }
}
#endif


private struct ChatSegment: View, Equatable {
    let items: [ChatEntry]
    let session: SessionState
    let newest: UUID?
    let notes: [ReplyNote]
    let bars: [UUID: BarReveal]
    let swapsInPlace: Bool
    @Environment(AppServices.self) private var services
    @Environment(Workspace.self) private var workspace
    @Environment(\.sendPath) private var path

    init(
        items: [ChatEntry], session: SessionState, newest: UUID?, notes: [ReplyNote], swapsInPlace: Bool,
        bar: (UUID) -> BarReveal?
    ) {
        self.items = items
        self.session = session
        self.swapsInPlace = swapsInPlace
        self.newest = newest.flatMap { id in items.contains { $0.id == id } ? id : nil }
        self.notes = notes.filter { note in items.contains { $0.holds(note.entry) } }
        bars = Dictionary(uniqueKeysWithValues: items.compactMap { item in bar(item.id).map { (item.id, $0) } })
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.items == rhs.items && lhs.newest == rhs.newest && lhs.notes == rhs.notes && lhs.bars == rhs.bars && lhs.swapsInPlace == rhs.swapsInPlace
            && lhs.session.id == rhs.session.id && lhs.session.projectID == rhs.session.projectID
    }

    static var turnGap: CGFloat { Spacing.block }

    var body: some View {
        ChatRows(Array(items.enumerated()), id: \.element.id, spacing: Conversation.spacing, enters: { enters($0.element) }) { _, item in
            row(item).benchSpot(item.id).layoutValue(key: ChatGap.self, value: item.gap)
        }
    }

    /// `swapsInPlace`：正在说的那句在原处换成回答，不淡。从水滴来的由它飞过来（`LandingLayer`），也不淡
    private func enters(_ entry: ChatEntry) -> AnyTransition {
        if path?.held(entry.id) == true { return .identity }
        if entry.arrivesLate { return .arrival }
        return switch entry.role {
        case .pi, .beat: swapsInPlace ? .identity : .entry
        case .outgoing, .notice: .entry
        default: .identity
        }
    }

    @ViewBuilder private func row(_ entry: ChatEntry) -> some View {
        switch entry.role {
        case .user, .outgoing: speech(entry).padding(.top, Self.turnGap)
        case .answer:
            AnswerBubble(
                id: entry.id, answer: entry.text, quote: entry.question.map { BubbleQuote(text: $0) }, look: .session,
                actions: MessageActions(text: entry.text, kind: .mine, session: MessageSession(session)))
        case .pi:
            ReplyBlock(entry: entry, session: session, notes: notes.filter { entry.holds($0.entry) }, newest: entry.id == newest, bar: bars[entry.id])
        // 在跑的那一轮会在眼前带着动画动（步数滚过去，又说一段时让开一档），成组的只管里面。上面恰好多出一条，滚动位置是当场跟过去的（`ContentLift`）：
        // 那一截也慢慢走的话，眼前的先跳开，再滑回来。哪一块会这样动，哪一块自己成组（Cue 页的动静也是）；不给每一条都挂：长对话每条一层，滚动白费
        case .process(let tools):
            RoundProcess(
                round: entry.id, tools: tools, past: entry.past, notes: notes.filter { entry.holds($0.entry) }, spoken: true, took: entry.took, session: session, message: entry.reply
            ).geometryGroup()
        case .beat(let beat):
            SpokenBeat(beat: beat, round: entry.round!, parted: entry.parted, session: session, message: entry.reply).geometryGroup()
        case .call(let call): HelperCard(call: call)
        case .finished(let task): FinishLine(task: task)
        case .notice(let notice) where notice.changesContext:
            ContextBoundary(id: entry.id, title: notice.label)
        case .notice(let notice):
            RoundEndNote(notice: notice)
        case .machine:
            MachineCards(text: entry.text)
        }
    }
}


extension ChatSegment {
    private func speech(_ entry: ChatEntry) -> some View {
        let message = MessageSession(session)
        let underway: SpeechBubble.Underway? = if case .outgoing(let request) = entry.role, let stage = Said.request(request).stage(at: services.speech, session: session) {
            SpeechBubble.Underway(said: .request(request), stage: stage, box: services.settings.replyDraftBinding(for: session.id))
        } else { nil }
        return SpeechBubble(
            id: entry.id, text: entry.text, underway: underway, fromCue: entry.fromCue, caller: entry.caller, look: .session,
            actions: underway.map { workspace.actions(on: $0.said, $0.stage, from: message, box: $0.box) }
                ?? MessageActions(text: SkillCall.shown(entry.text), kind: .mine, session: message))
    }
}

private extension ChatEntry {
    /// 同一轮的几条挨得近，别的照各条之间
    var gap: CGFloat? { joined ? Spacing.item : nil }
}

private extension ChatEntry.Role {
    var isBeat: Bool { if case .beat = self { true } else { false } }
}

extension ChatNotice {
    var icon: Icon {
        switch self {
        case .compacted: .renew
        case .declined: .declined
        case .unreadable: .unknown
        case .stopped, .truncated: .endSession
        }
    }
}

private struct RoundEndNote: View {
    let notice: ChatNotice

    var body: some View {
        NoteLine(icon: notice.icon) { Text(verbatim: notice.label) }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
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
/// Agent 此刻在做什么不写在这（发送中、运行工具、用了多久、几句没送到）：对话末尾的小人（`LiveRound`）与输入框上的水滴（`DropTray`）已经各说了一遍，
/// 页头又只在滚到最新时才出现（`ChatFollow.showsHeader`），正是那几处都看得见的时候。
/// 叫来帮忙的会话，步骤那一格写的是哪一家（`TaskName`），Agent 记号已经写了，不写两遍。
struct SessionSubtitle: View {
    let session: SessionState
    var step: String?
    /// 做到第几步
    var nth: Int?
    let delivery: DeliveryRequest?
    var tier: CueTier?
    var ending = false
    /// 它那件事做完了
    var done: UUID?
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette

    private enum Fact: Hashable { case step(String), agent, handed(CueTier), ending, ended, done(UUID), syncing }

    private var facts: [Fact] {
        var facts: [Fact] = []
        if session.calledBy == nil, let step { facts.append(.step(nth.map { TaskCopy.step(step, nth: $0) } ?? step)) }
        if session.agentMark != nil { facts.append(.agent) }
        // 写着第几步时让它：两样都写放不下，标题的菜单里换档那一项也写着
        if step == nil, let tier, tier != .yours { facts.append(.handed(tier)) }
        if let done { facts.append(.done(done)) } else if ending { facts.append(.ending) } else if session.staysEnded(by: delivery, at: services.speech) { facts.append(.ended) }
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
                case .done(let work): DoneNote(work: work)
                case .syncing: SyncingLabel()
                }
            }
        }
        .font(Self.font).lineLimit(1)
        .relaySpot(session: session.sessionID)
        .animation(Motion.fade, value: facts)
    }

    private static let font = Typography.toolbarSubtitle
}

struct EndedNote: View {
    @Environment(\.palette) private var palette

    var body: some View {
        let shown = SessionShown(status: .ended)
        HStack(spacing: Spacing.tight) {
            StateSign(shown: shown, side: 12)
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
            StateSign(shown: shown, side: 12)
            #endif
            Text(shown.label).emphasis(shown.needsYou ? .bold : nil).foregroundStyle(shown.labelTint(palette))
                .contentTransition(.opacity)
                .animation(Motion.fade, value: shown)
        }
    }
}
