import CueStore
import SwiftUI

/// 等你列一件任务一张卡（`TaskBoard.Held`）：标题是任务名，它在问你的每一步一块（步骤名、问的那句），块与块之间一道发丝线；
/// 别的步骤还在跑时，最后一块写一行"那一步 · 在做什么"。最先等你的那一步是什么状态，底下就起什么颜色的浪（`StateGrain`），
/// 状态不另写字：浪的颜色与它在这一列已经说了，读屏照念；没有话可写的（出错、中断）写状态。点卡进最先等你的那一步，点其余的块进各自的会话。
/// Cue 举着的（`held`，`BoardWaitGreat`）与手机总览里的（`lead`、`small`，`BoardWaitTile`）只写最先等你的那一步，整张卡是一颗钮。
struct BoardWaitCard: View {
    enum Look: Equatable {
        case column, held
        /// 总览里最急的那张；`alone`：等你的只有它
        case lead(alone: Bool)
        case small
    }

    let held: TaskBoard.Held
    var look = Look.column
    /// 正放到稍后的是哪件（`Workspace.parking`），由摆它的那一处给，不自己读：沉下去的那张从看板上撤掉时还要淡一会儿，自己读的话记号一清它就在原处闪回来
    let parking: Parking?
    @Environment(Workspace.self) private var workspace

    var body: some View {
        link {
            switch look {
            case .held: BoardWaitGreat(ask: held.asks[0], since: held.session.waitsSince)
            case .lead(let alone): BoardWaitTile(ask: held.asks[0], since: held.session.waitsSince, project: project, room: alone ? .whole : .lead, ebbs: ebbs)
            case .small: BoardWaitTile(ask: held.asks[0], since: held.session.waitsSince, project: project, room: .small, ebbs: ebbs)
            case .column:
                BoardWaitFace(held: held, project: project)
                // 列量完高又照那个高提一次，竖排把它平分给几块：要两行的那句只分到一行、截掉开头，卡底下空出一截
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, BoardCardMetrics.pad).padding(.bottom, BoardCardMetrics.shore)
                .padding(.horizontal, TaskMetrics.cardPadding)
                .waves(workspace.shown(held.asks[0].agent), of: held.session.id, radius: Radius.card, depth: BoardCardMetrics.waves, ebbs: ebbs)
                .paper(cornerRadius: Radius.card).contentShape(.rect(cornerRadius: Radius.card))
                .rowContainer(RoundedRectangle(cornerRadius: Radius.card), padding: TaskMetrics.cardPadding)
            }
        }
        .sinks(parking == Parking(task: held.item.id, sinks: true))
        .contextMenu { menu }
        .boardDim(project: held.project)
    }

    private var ebbs: Bool { parking?.task == held.item.id }
    private var project: Project? { workspace.named(held.item.project) }

    private var spoken: String {
        let moment = workspace.services.speech
        let asks = held.asks.map { ask in
            Dotted(ask.agent.name(at: moment).step, workspace.shown(ask.agent).label, ask.session.awaited?.line, workspace.shown(ask.agent).away?.title).spoken
        }
        let running = held.running.map { Dotted(BoardWaitAside.step(of: $0, at: moment), workspace.shown($0).label).spoken }
        return Dotted(held.agent.name(at: moment).title, asks.joined(separator: "，"), running.joined(separator: "，")).spoken
    }

    private func link(@ViewBuilder _ label: () -> some View) -> some View {
        let label = label()
        return BoardLink(to: held.session, role: look == .column && (held.asks.count > 1 || !held.running.isEmpty) ? .holder : .card) {
            #if os(macOS)
            Moments(next: SessionClock.Waited(since: held.session.waitsSince).discreteInput(after:)) { now in label.help(tip(at: now)) }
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
        CardActions(card: held.item.task, session: held.session)
    }

    #if os(macOS)
    private func tip(at now: Date) -> String {
        let first = held.asks[0]
        return Dotted(
            held.item.project?.shownName, first.session.awaited?.line ?? workspace.shown(first.agent).label,
            SessionClock.Waited(since: held.session.waitsSince).format(now)
        ).visible
    }
    #endif
}

/// 够宽时右边一列对齐：上面是哪家 Agent、等了多久，下面是哪个项目，写在问的那句的末行右头；
/// 窄了（iPad 并排的几列）标题会被挤得只剩几个字，时间与项目落到最底下一行。
private struct BoardWaitFace: View {
    let held: TaskBoard.Held
    let project: Project?
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @ScaledMetric(relativeTo: .footnote) private var roomy = BoardCardMetrics.roomy

    var body: some View {
        ViewThatFits(in: .horizontal) {
            arranged(beside: true).frame(minWidth: roomy, idealWidth: roomy, maxWidth: .infinity, alignment: .leading)
            arranged(beside: false).frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(.rect)
    }

    private func arranged(beside: Bool) -> some View {
        VStack(alignment: .leading, spacing: BoardCardMetrics.footGap) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
                    if held.item.task.isPinned { BoardPin() }
                    BoardCardTitle(held.agent.name(at: workspace.services.speech).title).foregroundStyle(palette.ink)
                }
                .font(Typography.bodyStrong).emphasis(.regular).frame(maxWidth: .infinity, alignment: .leading)
                HStack(alignment: .firstTextBaseline, spacing: Spacing.glyph) {
                    AgentMark(session: held.session, font: TaskMetrics.caption, named: false)
                    if beside { waited }
                }
                .fixedSize()
            }
            ForEach(Array(held.asks.enumerated()), id: \.element.id) { index, ask in
                if index == 0 {
                    BoardWaitAsk(ask: ask, project: beside ? project : nil)
                } else {
                    BoardRule()
                    BoardLink(to: ask.session, role: .part) { BoardWaitAsk(ask: ask) }
                }
            }
            if !held.running.isEmpty {
                BoardRule()
                ForEach(held.running, id: \.state.sessionID) { agent in
                    BoardLink(to: agent.state, role: .part) { BoardWaitAside(agent: agent) }
                }
            }
            if !beside {
                BoardFoot {
                    if let project { BoardProjectTag(project: project) } else { Color.clear.frame(width: 0) }
                    waited.fixedSize().frame(maxWidth: .infinity, alignment: .trailing)
                }
                .boardFootHeight(BoardCardMetrics.vitals)
            }
        }
    }

    private var waited: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.glyph) {
            TimeSpent(clock: .waiting(since: held.session.waitsSince)).font(TaskMetrics.caption).lineLimit(1)
        }
    }
}

/// 在问你的那一步：做的是其中一步时先写步骤名（正文墨，比标题小一档），下面是它问的那句。
private struct BoardWaitAsk: View {
    let ask: TaskBoard.Held.Ask
    var project: Project?
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.hair) {
            if let step = ask.agent.name(at: workspace.services.speech).step { BoardStep(step, ink: palette.ink) }
            BoardSigned(project: project) { tail in
                Text("\(Text(line)) \(tail)").font(TaskMetrics.caption).foregroundStyle(palette.ink2)
                    .lineLimit(Self.lines).truncationMode(.head).multilineTextAlignment(.leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    private var line: AttributedString {
        if let asked = ask.session.awaited?.line { return AttributedString(asked) }
        let shown = workspace.shown(ask.agent)
        return shown.sentence(shown.undelivered?.text, tint: shown.labelTint(palette))
    }

    private static let lines = 3
}

/// 这件任务别的步骤还在跑：一行小字，步骤名在前，行尾是它此刻的状态（同进行中卡上的状态字），上下文快满时换成读数；放不下时省略步骤名。
/// 没有自己的步骤名时不把任务名再写一遍，写它做到哪了（`BoardNow`）。
private struct BoardWaitAside: View {
    let agent: SessionListItem
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        let pulse = workspace.shownPulse(of: agent)
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if let step = agent.name(at: workspace.services.speech).step {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
                    if let shown = pulse.shown { AgentGrain(agent: agent.state.agent, shown: shown, side: 13) }
                    Text(verbatim: step).foregroundStyle(palette.ink2)
                    Spacer(minLength: Spacing.tight)
                    if pulse.fullContext == nil { BoardWord(pulse: pulse, alignment: .trailingFirstTextBaseline).fixedSize() }
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
                    if let shown = pulse.shown { AgentGrain(agent: agent.state.agent, shown: shown, side: 13) }
                    BoardNow(pulse: pulse, said: SessionProgress.said(of: agent.state), lines: 1)
                }
            }
            BoardMeter(meter: pulse.fullContext, gap: .leading)
        }
        .font(TaskMetrics.caption)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    static func step(of agent: SessionListItem, at moment: Speech.Moment) -> String {
        let name = agent.name(at: moment)
        return name.step ?? name.title
    }
}

/// 页上有会话此刻够不着：哪几台 Mac。一页只写一处，卡与行上只褪色（`SessionShown.still`）；怎么办写在回复框的发送钮上。
struct AwayMark: View {
    let macs: [MacAway]
    @Environment(\.palette) private var palette

    var body: some View {
        if let first = macs.first {
            HStack(spacing: Spacing.tight) {
                AwayGlyph(remoteOff: first.remoteOff, side: Self.side)
                Text(verbatim: macs.map(\.mac).formatted(.list(type: .and, width: .narrow))).lineLimit(1)
            }
            .foregroundStyle(palette.ink3)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: macs.map(\.title).formatted(.list(type: .and))))
            .transition(.opacity)
        }
    }

    private static let side: CGFloat = 15
}

/// 够不着的那台 Mac：离线的闭着眼，只是关了手机遥控的醒着。
struct AwayGlyph: View {
    let remoteOff: Bool
    let side: CGFloat
    @Environment(\.palette) private var palette

    var body: some View {
        if remoteOff {
            Image(.mac).font(Glyph.at(side * 0.75)).foregroundStyle(palette.ink3).readerHidden(true)
        } else {
            FileGlyph(.asleep, side: side)
        }
    }
}
