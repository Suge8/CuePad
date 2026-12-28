import CueStore
import SwiftUI

/// 等你的一件任务，一张卡：一行小字写它的状态与任务名，底下是要你定的那一句，它是主角。同一件里别的步骤也在问你的一步一块，块与块之间一道发丝线；
/// 还在跑的步骤最后写一行。最先等你的那一步是什么状态，卡沿就透什么光（`StateGlow`）。
/// 点卡进最先等你的那一步，点其余的块进各自的会话。Cue 举着的只写最先等你的那一步（`BoardWaitGreat`），整张卡是一颗钮。
struct BoardWaitCard: View {
    let held: TaskBoard.Held
    var project: Project?
    let place: Place
    @Environment(Workspace.self) private var workspace

    enum Place: Equatable {
        /// 四列里等你的那一列；`lead`：排在最前的一张，那一句写得最大、给一颗去处
        case column(lead: Bool)
        /// 手机的总览
        case overview(lead: Bool)
        /// Cue 在天上举着
        case held
    }

    var body: some View {
        link {
            switch place {
            case .held: BoardWaitGreat(ask: held.asks[0], since: held.session.stateSince)
            case .column(let lead): BoardWaitFace(held: held, project: project, lead: lead, column: true)
                // 列量完高又照那个高提一次，竖排把它平分给几块：要两行的那句只分到一行、截掉开头，卡底下空出一截
                .fixedSize(horizontal: false, vertical: true)
            case .overview(let lead): BoardWaitFace(held: held, lead: lead, column: false)
            }
        }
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

struct BoardWaitFace: View {
    let held: TaskBoard.Held
    var project: Project?
    let lead: Bool
    /// 列里的卡底下写哪个项目、等了多久；总览里等了多久在头一行末尾，字与底下在跑的同一条左缘
    let column: Bool
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    /// 总览里左边那条沿多宽：只放状态，等你的透着光、在跑的是网点，字从它右边起
    static let gutter: CGFloat = 44

    private var others: Bool { held.asks.count > 1 || !held.running.isEmpty }
    private var radius: CGFloat { lead ? Radius.field : Radius.card }
    private var reach: CGFloat { column ? BoardCardMetrics.glow : Self.gutter }

    var body: some View {
        VStack(alignment: .leading, spacing: BoardCardMetrics.footGap) {
            BoardWaitAsk(ask: held.asks[0], pinned: held.item.task.isPinned, size: lead ? column ? .lead : .great : .regular) {
                if column { AgentMark(session: held.session, font: TaskMetrics.caption, named: false) } else { TimeSpent(clock: .waiting(since: held.session.stateSince)).fixedSize() }
            }
            // 宽屏上 Cue 就在旁边举着同一件、那张有去处：一件事只画一颗，这张整张能点
            if lead, !column { BoardWaitStep(session: held.session).padding(.top, Spacing.item).padding(.bottom, others ? Spacing.item : 0) }
            ForEach(held.asks.dropFirst()) { ask in
                BoardRule()
                BoardLink(to: ask.session, role: .part) { BoardWaitAsk(ask: ask, after: held.asks[0], size: .regular) { EmptyView() } }
            }
            if !held.running.isEmpty {
                BoardRule()
                ForEach(held.running, id: \.state.sessionID) { agent in
                    BoardLink(to: agent.state, role: .part) { BoardWaitAside(agent: agent) }
                }
            }
            if column { BoardWaitFoot(held: held, project: project) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, lead && !column ? Spacing.panel : Spacing.group)
        .padding(.leading, reach).padding(.trailing, column ? TaskMetrics.cardPadding : Spacing.panel)
        .background { StateGlow(shown: workspace.shown(held.asks[0].agent), reach: reach, radius: radius, wide: lead) }
        .paper(cornerRadius: radius)
        .contentShape(.rect(cornerRadius: radius))
        .rowContainer(RoundedRectangle(cornerRadius: radius), padding: TaskMetrics.cardPadding)
    }
}

/// 在问你的一步：状态字与名字一行小字，底下是它问的那一句。出了事、没有那一句的，状态字就是那一句。
private struct BoardWaitAsk<Trail: View>: View {
    enum Size { case regular, lead, great }

    let ask: TaskBoard.Held.Ask
    var pinned = false
    /// 卡里别的一步，头一步是哪个：写步骤名，不把任务名再写一遍；没有步骤名、状态又同头一步一样的，这一行没有可写的
    var after: TaskBoard.Held.Ask?
    let size: Size
    @ViewBuilder let trail: Trail
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    private var shown: SessionShown { workspace.shown(ask.agent) }
    private var asked: String? { ask.session.awaited?.line }

    var body: some View {
        VStack(alignment: .leading, spacing: size == .regular ? Spacing.hair : Spacing.glyph) {
            if name != nil || !repeats { head }
            Text(unwidowed: asked ?? shown.label).font(font).lineHeight(size == .regular ? nil : .multiple(factor: Self.tight))
                .lineLimit(size == .regular ? 2 : 3).truncationMode(.head).multilineTextAlignment(.leading)
                .foregroundStyle(asked == nil ? shown.labelTint(palette) : palette.ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    private var head: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
                if pinned { BoardPin() }
                if asked == nil { Text(verbatim: name ?? "") } else { stateAndName }
            }
            .foregroundStyle(palette.ink2)
            .frame(maxWidth: .infinity, alignment: .leading)
            trail
        }
        .font(TaskMetrics.head).lineLimit(1)
    }

    /// 窄列里两样放不下时只写名字：是什么状态，卡沿的颜色已经说了
    private var stateAndName: some View {
        let both = Text(shown.sentence(name, tint: shown.labelTint(palette), bold: TaskMetrics.headBold))
        return ViewThatFits(in: .horizontal) {
            both
            both.frame(idealWidth: Self.roomy, maxWidth: .infinity, alignment: .leading)
            if let name { Text(verbatim: name) } else { both }
        }
    }

    /// 这么宽的一行才值得把名字截短了与状态字一起写
    private static var roomy: CGFloat { 200 }

    /// 状态同头一步一样，或者状态字就是底下那一句
    private var repeats: Bool { after.map { asked == nil || workspace.shown($0.agent).label == shown.label } ?? false }

    /// 圆体自己的行高给大字松了：几行散开，读不成一句
    private static var tight: CGFloat { 1.28 }

    private var name: String? {
        let name = ask.agent.name(at: workspace.services.speech)
        return after != nil ? name.step : Dotted(name.title, name.step).visible
    }

    private var font: Font {
        switch size {
        case .regular: Typography.bodyStrong
        case .lead: Typography.heading
        case .great: Typography.ask
        }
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
        .font(TaskMetrics.head)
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

private struct BoardWaitFoot: View {
    let held: TaskBoard.Held
    let project: Project?

    var body: some View {
        BoardFoot(glyph: BoardCardMetrics.footGlyph) {
            if let project { BoardProjectTag(project: project) } else { Color.clear.frame(width: 0) }
            HStack(spacing: Spacing.glyph) {
                MacOffMark(session: held.session)
                TimeSpent(clock: .waiting(since: held.session.stateSince)).lineLimit(1).fixedSize()
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .font(TaskMetrics.caption)
        .boardFootHeight(BoardCardMetrics.vitals)
    }
}
