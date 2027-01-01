import CueStore
import SwiftUI

struct RecapPreview: View {
    let session: SessionState
    let prompt: String
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: Conversation.spacing) {
            Text(verbatim: String(localized: "最近一轮，完整对话还在同步")).font(Typography.caption).foregroundStyle(palette.ink3)
            UserBubble(id: session.id, stored: prompt, look: .session)
            if session.pendingPrompt == nil, let reply = session.lastReply { MarkdownText(source: reply) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 你发出第一句（送没送达都算）就淡掉：叠层只改透明度，不靠滚动内容里的移除过渡（滚动区里的移除不播淡出，一帧切掉），也不把新气泡顶在下面。
struct BlankChat: View {
    let shown: Bool
    let readingWidth: CGFloat
    let inset: CGFloat
    @Environment(\.chatBottomInset) private var bottomInset

    var body: some View {
        GeometryReader { proxy in
            EmptyState(mascot: .welcome, title: "还没有消息", message: "输入第一条消息")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, ChatLayout.margin(proxy.size.width, readingWidth: readingWidth, inset: inset))
        }
            .padding(.bottom, bottomInset)
            .opacity(shown ? 1 : 0)
            .animation(Motion.fade, value: shown)
            .allowsHitTesting(false)
            .readerHidden(!shown)
    }
}


/// 一轮留下的：过程一行，最后的回答；它写到的文件就在正文里。
struct ReplyBlock: View {
    let entry: ChatEntry
    let tools: ChatMessage.Tools?
    let session: SessionState
    let notes: [ReplyNote]
    var newest = false
    var bar: BarReveal?
    var fadesIn = true
    @Environment(\.chatAsk) private var ask
    @Environment(\.chatAnchor) private var anchor

    var body: some View {
        RecordingStack(spacing: Spacing.item, laid: { [anchor, id = entry.id, lead = entry.spoken ? RoundProcess.lead : nil] placed, _ in
            anchor?.leads(lead.flatMap { lead in placed.first { $0.subview[ChatSpoken.self] == id }.map { max(0, $0.top - lead) } } ?? 0, of: id)
        }) {
            RoundProcess(tools: tools, past: entry.past, notes: notes, spoken: entry.spoken, took: entry.took, session: session, message: entry.id, fadesIn: fadesIn)
            MarkdownText(source: entry.text, spoken: entry.id, notes: notes.filter { $0.entry == entry.id }, ask: newest ? ask : nil, reveal: newest ? .newest : .landed).equatable()
                #if os(iOS)
                .environment(\.passageEntry, entry.id)
                #endif
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
                .roundMenu(actions)
                .padding(.top, entry.spoken && tools?.lastSaid != nil ? RoundProcess.apart : 0)
                .layoutValue(key: ChatSpoken.self, value: entry.id)
            UnwrittenWorks(reply: entry.id)
        }
        .environment(\.revealEntry, entry.id)
        .roundBar(actions, bar, newest: newest)
        .layoutValue(key: ChatAnswer.self, value: true)
    }

    private var actions: MessageActions { MessageActions(text: entry.text, kind: .reply, session: MessageSession(session)) }
}


struct MachineCards: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.tight) {
            ForEach(Array((MessageEnvelope.parse(text) ?? [MessageEnvelope(name: "", body: text)]).enumerated()), id: \.offset) { _, envelope in
                MachineCard(note: MachineNote(envelope))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MachineCard: View {
    let note: MachineNote
    @Environment(\.palette) private var palette
    @State private var open = false

    var body: some View {
        Fold(open: $open, toggles: !note.detail.isEmpty) {
            NoteLine(icon: note.fromFireCode ? .fireCode : .extensionNote, open: note.detail.isEmpty ? nil : open) {
                Text(note.who).foregroundStyle(palette.ink3).fixedSize()
                Text(note.line).foregroundStyle(note.failed ? palette.failure : palette.ink2)
                    .lineLimit(open ? nil : 2).frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .ignore).accessibilityLabel("\(note.who)：\(note.line)")
        } content: {
            if open { NoteThread { MarkdownText(source: note.detail).equatable() } }
        }
    }
}


/// 在跑的一轮：过程接在对话末尾，Mac 上正在说的那句跟在最后，角色在下面。这一轮做完，对话里的回答（`ReplyBlock`）在原处接上同样的排法。
/// 子代理的读数跟着角色（它右边第一行末尾）；Agent 歇了、子代理也都停了就没有角色，读数自己一行留在原处。
/// 读数所在的那一行整行是名册的开合钮，名册朝上长（`RisingFold`）：钮在对话最末，它与回复框都不动
/// 在跑的那一步只在一处说：过程收着时由角色旁说，展开着由列表那行说（这家跑完才列得出的除外，`listsRunningSteps`）。
/// 只看开合，不等那一行到了才让：它攒一秒才写进库（`AppServices.progressPace`），等的话每步开头命令都先在角色旁闪一下；
/// 手机上状态又比过程晚，刚跑完的那一步会在角色旁再冒出来
/// 摆不摆过程只看库里这一轮还开着没有（`pendingTools`），不看 Agent 此刻的状态：Mac 上状态先歇下，回答过一会儿才读进库。
/// 手机上状态与对话分两条队列同步，谁先到都有：回答先到时，已经落进回答的那份读出来就没有了（`CueStore.withProcess`）；
/// 状态先到时过程先撤、回答随后接上，不在这里猜后面还有没有回答（一句没说就收尾的轮猜不出来）
struct LiveRound: View {
    let session: SessionState
    let messages: [ChatMessage]
    var draft: String?
    var speaking = false
    var swapsInPlace = false
    /// 角色此刻摆不摆：Mac 上正在说的那句出来时它先让开（`nil`），会话仍在跑
    let figure: FigureLive?
    let handoff: FigureHandoff
    let floating: CGFloat
    /// 对话最末是那一排操作时它已经占去的高
    let taken: CGFloat
    @State private var rosterOpen = DebugHooks.toolsOpen
    @Environment(\.chatFolds) private var folds

    var body: some View {
        let open = session.pendingTools
        let agents = session.runtimeSubagents, helpers = SubagentSummary(agents)
        VStack(alignment: .leading, spacing: Conversation.spacing) {
            RoundProcess(tools: open, draft: draft, speaking: speaking, session: session, fadesIn: !swapsInPlace)
                // 它又说一段时带着动画让开一档，只管里面的。上面恰好多出一条，滚动位置是当场跟过去的（`ContentLift`）：那一截也慢慢走的话，眼前的先跳开，再滑回来。
                // 哪一块会在眼前这样挪，哪一块自己挂（Cue 页的动静也是）。不给每一条都挂：长对话每条一层，滚动白费
                .geometryGroup()
                .transition(swapsInPlace ? .asymmetric(insertion: .entry, removal: .identity) : .entry)
            ChatLiveSlot(spacing: Conversation.spacing, floating: floating, taken: taken) {
                RisingFold(open: $rosterOpen, toggles: helpers != nil, press: .mark) {
                    FigureRow(helpers: helpers, open: rosterOpen, alone: FigureLive(session: session) == nil, figure: figureBesideProcess, handoff: handoff)
                } content: { unfolded in
                    if unfolded, helpers != nil { SubagentRoster(agents: agents).padding(.bottom, Spacing.item) }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .layoutValue(key: ChatRound.self, value: Chat.round(open, speaking: draft != nil))
    }

    private var figureBesideProcess: FigureLive? {
        let tools = session.pendingTools, unfolded = folds?.unfolded(tools) == true
        let listsRunning = tools?.items.last?.runningSince != nil || session.agent.known?.listsRunningSteps == true
        var live = figure
        live?.saysStep = !(unfolded && listsRunning)
        return live
    }
}

private struct FigureRow: View {
    let helpers: SubagentSummary?
    let open: Bool
    /// 会话这边没有要摆角色的了（Agent 歇了、子代理都停了）：读数自己一行，还在散开的角色不再带着它
    let alone: Bool
    let figure: FigureLive?
    let handoff: FigureHandoff
    @Environment(\.buttonHovered) private var hovered

    var body: some View {
        let readout = helpers.map { SubagentReadout(summary: $0, open: open, hovered: hovered) }
        VStack(alignment: .leading, spacing: 0) {
            if alone, let readout { readout.frame(minHeight: Note.lineHeight) }
            LiveFigure(live: figure, handoff: handoff, helpers: alone ? nil : readout)
        }
        // 角色那一层自己不接点按（`Unlifted`），按钮按这一整行的框认
        .contentShape(.rect)
        .accessibilityIdentifier("live-helpers")
    }
}

extension View {
    func shimmering() -> some View { modifier(Shimmer()) }
}

struct DoingLine: View {
    let text: String

    var body: some View {
        ZStack(alignment: .topLeading) {
            Text(text).shimmering().id(text).transition(Motion.reduced ? .handOff : .rise)
        }
        .animation(Motion.nudge, value: text)
    }
}

extension AnyTransition {
    static var rise: AnyTransition {
        .asymmetric(
            insertion: .modifier(active: Rise(away: true), identity: Rise(away: false)).animation(Motion.nudge?.delay(Motion.Fade.yield)),
            removal: .opacity.animation(Motion.yield))
    }
}

private struct Rise: ViewModifier {
    let away: Bool

    func body(content: Content) -> some View {
        content.offset(y: away ? 6 : 0).blur(radius: away ? 3 : 0).opacity(away ? 0 : 1)
    }
}


struct Shimmer: ViewModifier {
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        if Motion.loops {
            content
                .foregroundStyle(palette.ink3)
                .overlay { LoopLayer(kind: .sheen, color: palette.ink).mask { content } }
        } else {
            content.foregroundStyle(palette.ink2)
        }
    }
}
