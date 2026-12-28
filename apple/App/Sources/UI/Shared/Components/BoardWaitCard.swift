import CueStore
import SwiftUI

/// 等你的一件任务，一张卡，看板的列里、手机的总览里、Cue 举着的（`CueDeck`）同一种：要你定的那一句在最上面，左下是哪件任务、哪个项目、哪家 Agent、等了多久，
/// 右下角一颗像素球（`StateOrb`），最先等你的那一步是什么状态就是什么颜色；状态不再写字，读屏照念。同一件里别的步骤也在问你的一步一块，块与块之间一道发丝线；
/// 还在跑的步骤写一行。点卡进最先等你的那一步，点其余的块进各自的会话；整张卡点得进去，不另画按钮。
struct BoardWaitCard: View {
    let held: TaskBoard.Held
    let project: Project?
    let place: Place
    @Environment(Workspace.self) private var workspace

    enum Place: Equatable {
        /// 四列里等你的那一列；`lead`：排在最前的一张，那一句写得最大、球最大
        case column(lead: Bool)
        /// 手机的总览
        case overview(lead: Bool)
        /// Cue 在天上举着：只写最先等你的那一步
        case held

        var leads: Bool {
            switch self {
            case .column(let lead), .overview(let lead): lead
            case .held: true
            }
        }

        var isColumn: Bool { if case .column = self { true } else { false } }
    }

    var body: some View {
        link { BoardWaitFace(held: held, project: project, place: place) }
            .contextMenu { menu }
            .boardDim(project: held.project)
    }

    private var spoken: String {
        let moment = workspace.services.speech
        let asks = held.asks.map { ask in
            Dotted(ask.agent.name(at: moment).step, workspace.shown(ask.agent).label, ask.session.awaited?.line).spoken
        }
        let running = held.running.map { Dotted(BoardWaitAside.step(of: $0, at: moment), workspace.shown($0).label).spoken }
        return Dotted(held.agent.name(at: moment).title, asks.joined(separator: "，"), running.joined(separator: "，")).spoken
    }

    private func link(@ViewBuilder _ label: () -> some View) -> some View {
        let label = label()
        return BoardLink(to: held.session, role: place != .held && (held.asks.count > 1 || !held.running.isEmpty) ? .holder : .card) {
            #if os(macOS)
            Moments(next: SessionClock.Waited(since: held.session.stateSince).discreteInput(after:)) { now in label.help(tip(at: now)) }
            #else
            label
            #endif
        }
        .accessibilityLabel(spoken)
        .accessibilityActions {
            ForEach(held.asks.dropFirst().map(\.agent) + held.running, id: \.state.sessionID) { agent in
                Button(String(localized: "打开 \(BoardWaitAside.step(of: agent, at: workspace.services.speech))")) {
                    workspace.openSession(agent.state.id, sessionID: agent.state.sessionID)
                }
            }
            menu
        }
        .completionAsks(claiming: held.item.task.id)
    }

    @ViewBuilder private var menu: some View {
        CardActions(card: held.item.task, opens: true, session: held.session)
    }

    #if os(macOS)
    private func tip(at now: Date) -> String {
        let first = held.asks[0]
        return Dotted(
            workspace.catalog?.project(held.project)?.shownName, first.session.awaited?.line ?? workspace.shown(first.agent).label,
            SessionClock.Waited(since: held.session.stateSince).format(now)
        ).visible
    }
    #endif
}

private struct BoardWaitFace: View {
    let held: TaskBoard.Held
    let project: Project?
    let place: BoardWaitCard.Place
    @Environment(Workspace.self) private var workspace

    private var lead: Bool { place.leads }
    /// 列里的跟着旁边几列的卡，别处的大一档
    private var radius: CGFloat { place.isColumn ? lead ? Radius.sheet : Radius.card : lead ? Radius.field : Radius.sheet }
    private var orb: StateOrb.Size {
        guard lead else { return .whole }
        return place.isColumn ? .rising(Self.columnBall, cell: Self.columnCell, corner: radius) : .rising(120, cell: 3, corner: radius)
    }

    var body: some View {
        let sheet = Color.clear.overlay(alignment: .bottomTrailing) {
            StateOrb(shown: workspace.shown(held.asks[0].agent), size: orb).padding([.bottom, .trailing], lead ? 0 : Self.inset)
        }
        if place == .held {
            words.stacked(.words)
                .background { sheet.paper(cornerRadius: radius, lifted: true).stacked(.sheet) }
                .contentShape(.rect(cornerRadius: radius))
        } else {
            words
                .background { sheet }
                .paper(cornerRadius: radius)
                .contentShape(.rect(cornerRadius: radius))
                .rowContainer(RoundedRectangle(cornerRadius: radius), padding: Self.inset)
                // 照高提给它时竖排把高平分给几块：要两行的那句只分到一行、截掉开头，卡底下空出一截
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 排在最前的一张，那一句占满一行、球在它底下；小的一张球就在字的右边。字不压在球上
    private var words: some View {
        VStack(alignment: .leading, spacing: 0) {
            BoardWaitAsk(ask: held.asks[0], named: held.asks.count > 1, lead: lead)
                .padding(.trailing, lead ? 0 : clear)
            VStack(alignment: .leading, spacing: Spacing.item) {
                if place != .held { others }
            }
            .padding(.trailing, clear)
            Spacer(minLength: lead ? max(Spacing.block, orb.height + Spacing.group - Self.footing) : Spacing.item)
            BoardWaitFoot(held: held, project: project, stacks: lead).padding(.trailing, clear)
        }
        .padding(.horizontal, Self.inset).padding(.top, lead ? Self.inset : Spacing.group).padding(.bottom, lead ? Self.inset : Spacing.group)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 球占掉的那一截（从字的右边算起）
    private var clear: CGFloat { orb.width + Spacing.group - (lead ? Self.inset : 0) }

    @ViewBuilder private var others: some View {
        ForEach(held.asks.dropFirst()) { ask in
            BoardRule().padding(.top, Spacing.item)
            BoardLink(to: ask.session, role: .part) { BoardWaitAsk(ask: ask, named: true, lead: false) }
        }
        ForEach(held.running, id: \.state.sessionID) { agent in
            BoardLink(to: agent.state, role: .part) { BoardWaitAside(agent: agent) }
                .padding(.top, Spacing.item)
        }
    }

    private static let inset = Spacing.block
    /// 球旁边那两行字连卡的下边距多高
    private static let footing: CGFloat = 52
    /// 看板列里的一颗多大、一格多大：iPad 的列窄，球小、格子跟着细
    #if os(iOS)
    private static let (columnBall, columnCell): (CGFloat, CGFloat) = (72, 2)
    #else
    private static let (columnBall, columnCell): (CGFloat, CGFloat) = (108, 3)
    #endif
}

/// 在问你的一步问的那一句；出了事、没有话的，状态字就是那一句。一件里几步都在问时，底下写是哪一步（`named`）。
private struct BoardWaitAsk: View {
    let ask: TaskBoard.Held.Ask
    let named: Bool
    let lead: Bool
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.hair) {
            if lead {
                // 高是给定的（Cue 举着的那张）时，放不下就退一档
                ViewThatFits(in: .vertical) { line(Typography.wait, lines: 5); line(Typography.body, lines: 3) }
            } else {
                line(Typography.bodyStrong, lines: 3)
            }
            if named, let step = ask.agent.name(at: workspace.services.speech).step {
                Text(verbatim: step).font(Typography.meta).foregroundStyle(palette.ink3).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    /// 截的是末行的开头：要你定什么多半在句尾
    private func line(_ font: Font, lines: Int) -> some View {
        let shown = workspace.shown(ask.agent), asked = ask.session.awaited?.line
        return Text(wholeWords: asked ?? shown.label).font(font).emphasis(.regular)
            .lineLimit(lines).truncationMode(.head).multilineTextAlignment(.leading)
            .foregroundStyle(asked == nil ? shown.labelTint(palette) : palette.ink)
    }
}

/// 这件任务别的步骤还在跑：一行小字，写哪一步；没有自己的步骤名时写它做到哪了，不把任务名再写一遍。
private struct BoardWaitAside: View {
    let agent: SessionListItem
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        let pulse = workspace.pulse(of: agent), step = agent.name(at: workspace.services.speech).step
        HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
            if let shown = pulse.shown { StateDot(shown: shown) }
            Text(verbatim: step ?? SessionProgress.said(of: agent.state) ?? pulse.shown?.label ?? "").foregroundStyle(palette.ink2)
        }
        .font(Typography.meta)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    static func step(of agent: SessionListItem, at moment: Speech.Moment) -> String {
        let name = agent.name(at: moment)
        return name.step ?? name.title
    }
}

/// 它的 Mac 没开、话发不过去：等你的卡上、会话行里写在等了多久前面的一个记号。哪一台、什么时候能发写在"几件等你"旁边与回复框上。
struct MacOffMark: View {
    let session: SessionState
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette

    var body: some View {
        if let off = MacUnreachable(session, at: services.speech) {
            Image(.mac).font(Glyph.small).foregroundStyle(palette.ink3).iconLabel(off.title).transition(.opacity)
        }
    }
}

/// 哪件任务；哪个项目、哪家 Agent、等了多久。排在最前的一张两行（`stacks`），别的一行，放不下时（iPad 的窄列、辅助字号）也是两行。
private struct BoardWaitFoot: View {
    let held: TaskBoard.Held
    let project: Project?
    let stacks: Bool
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        Group {
            if stacks {
                stacked
            } else {
                ViewThatFits(in: .horizontal) {
                    // 名字放不下时截短它；短得认不出了才分两行
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.item) { name.frame(idealWidth: Self.legible, alignment: .leading); facts.layoutPriority(1) }
                    stacked
                }
            }
        }
        .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
    }

    private static let legible: CGFloat = 88

    private var stacked: some View {
        VStack(alignment: .leading, spacing: Spacing.hair) { name; facts }
    }

    private var name: some View {
        let name = held.agent.name(at: workspace.services.speech)
        return HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
            if held.item.task.isPinned { BoardPin() }
            Text(verbatim: Dotted(name.title.textGlyphs, held.asks.count > 1 ? nil : name.step).visible)
        }
        .font(stacks ? Typography.secondary : Typography.meta).foregroundStyle(palette.ink2)
    }

    private var facts: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
            if let project {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
                    ProjectGlyph(project: project, size: TaskMetrics.cardGlyph).padding(.horizontal, -ProjectGlyph.margin / 2)
                    if stacks { Text(project.shownName) }
                }
            }
            AgentMark(session: held.session, font: Typography.meta, named: false).fixedSize()
            MacOffMark(session: held.session)
            Group {
                if answered { Text("回答已写好") } else { LiveText(style: SessionClock.waiting(since: held.session.stateSince).live(.span)) }
            }
            .fixedSize()
        }
        .font(Typography.meta).foregroundStyle(palette.ink3)
    }

    /// 它的 Mac 没开，回答先写好了，醒了就去发
    private var answered: Bool {
        guard let question = held.session.answerableQuestion, MacUnreachable(held.session, at: workspace.services.speech) != nil else { return false }
        return workspace.services.settings.draftAnswer(for: held.session.id).answers(question)
    }
}
