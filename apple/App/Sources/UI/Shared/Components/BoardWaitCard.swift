import CueStore
import SwiftUI

/// 等你列一件任务一张卡（`TaskBoard.Held`）：标题是任务名，它在问你的每一步一块（步骤名、问的那句），块与块之间一道发丝线；
/// 别的步骤还在跑时，最后一块写一行"那一步 · 在做什么"。点卡进最先等你的那一步，点其余的块进各自的会话。
struct BoardWaitCard: View {
    let held: TaskBoard.Held
    let project: Project?
    @Environment(Workspace.self) private var workspace
    @Environment(\.boardRow) private var row

    var body: some View {
        link {
            VStack(alignment: .leading, spacing: BoardCardMetrics.footGap) {
                BoardWaitFace(held: held).frame(maxHeight: row ? .infinity : nil, alignment: .top)
                BoardWaitFoot(held: held, project: project)
            }
            .padding(.vertical, BoardCardMetrics.pad).boardCard(.waiting)
            .rowContainer(RoundedRectangle(cornerRadius: Radius.card), padding: TaskMetrics.cardPadding)
        }
        .contextMenu { menu }
        .boardDim(project: held.project)
    }

    private var spoken: String {
        let moment = workspace.services.speech
        let asks = held.asks.map { ask in
            Dotted(ask.agent.name(at: moment).step, workspace.shown(ask.agent).label, BoardWaitAsk.question(of: ask)).spoken
        }
        let running = held.running.map { Dotted(BoardWaitAside.step(of: $0, at: moment), workspace.shown($0).label).spoken }
        return Dotted(held.agent.name(at: moment).title, asks.joined(separator: "，"), running.joined(separator: "，")).spoken
    }

    private func link(@ViewBuilder _ label: () -> some View) -> some View {
        let label = label()
        return BoardLink(to: held.session, role: held.asks.count > 1 || !held.running.isEmpty ? .holder : .card) {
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
        .completionAsks(claiming: held.item?.task.id)
    }

    @ViewBuilder private var menu: some View {
        if let item = held.item {
            CardActions(card: item.task, opens: true, session: held.session)
        } else {
            SessionActions(session: held.session)
        }
    }

    #if os(macOS)
    private func tip(at now: Date) -> String {
        let first = held.asks[0]
        return Dotted(
            workspace.catalog?.project(held.project)?.shownName, first.deciding ? first.session.asked.line : workspace.shown(first.agent).label,
            SessionClock.Waited(since: held.session.stateSince).format(now)
        ).visible
    }
    #endif
}

private struct BoardWaitFace: View {
    let held: TaskBoard.Held
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: BoardCardMetrics.footGap) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
                    if held.item?.task.isPinned == true { BoardPin() }
                    BoardCardTitle(held.agent.name(at: workspace.services.speech).title).foregroundStyle(palette.ink)
                }
                .font(Typography.bodyStrong).frame(maxWidth: .infinity, alignment: .leading)
                AgentMark(session: held.session, font: TaskMetrics.caption, named: false)
            }
            ForEach(Array(held.asks.enumerated()), id: \.element.id) { index, ask in
                if index == 0 {
                    BoardWaitAsk(ask: ask)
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
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }
}

/// 在问你的那一步：做的是其中一步时先写步骤名（正文墨，比标题小一档），下面是状态字与它问的那句。
private struct BoardWaitAsk: View {
    let ask: TaskBoard.Held.Ask
    @Environment(Workspace.self) private var workspace
    @Environment(\.boardRow) private var row
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.hair) {
            if let step = ask.agent.name(at: workspace.services.speech).step { BoardStep(step, ink: palette.ink) }
            Text(line).font(TaskMetrics.caption).foregroundStyle(palette.ink2)
                .lineLimit(row ? 1 : Self.lines).multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    private var line: AttributedString {
        let shown = workspace.shown(ask.agent)
        var status = AttributedString(shown.label)
        status.font = TaskMetrics.captionBold
        status.foregroundColor = palette.waiting
        guard let question = Self.question(of: ask) else { return status }
        return status + AttributedString("  " + question)
    }

    static func question(of ask: TaskBoard.Held.Ask) -> String? {
        ask.deciding ? SessionProgress.firstLine(ask.session.question?.displayText ?? ask.session.detail) : SessionProgress.firstSentence(ask.session.lastReply)
    }

    private static let lines = 2
}

/// 这件任务别的步骤还在跑：一行小字，步骤名在前，行尾是它此刻的状态（同进行中卡上的状态字）。
private struct BoardWaitAside: View {
    let agent: SessionListItem
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        let pulse = workspace.pulse(of: agent)
        HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
            if let shown = pulse.shown { StateDot(shown: shown, size: Self.mark) }
            Text(verbatim: Self.step(of: agent, at: workspace.services.speech)).foregroundStyle(palette.ink2)
            Spacer(minLength: Spacing.item)
            BoardWord(pulse: pulse).fixedSize()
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

    private static let mark: CGFloat = 8
}

private struct BoardWaitFoot: View {
    let held: TaskBoard.Held
    let project: Project?

    var body: some View {
        BoardFoot(glyph: BoardCardMetrics.footGlyph) {
            if let project { BoardProjectTag(project: project) } else { Color.clear.frame(width: 0) }
            HStack { Spacer(minLength: 0); TimeSpent(clock: .waiting(since: held.session.stateSince)).lineLimit(1).fixedSize() }
        }
        .font(TaskMetrics.caption)
        .boardFootHeight(BoardCardMetrics.vitals)
    }
}

extension TaskBoard.Held {
    /// 手机竖屏的一行里卡一样高（`BoardRowLane`）：这张卡比只问一句、没有步骤的卡多出几行字、几道发丝线。
    func rowExtra(at moment: Speech.Moment) -> BoardRowExtra {
        let steps = asks.count(where: { $0.agent.name(at: moment).step != nil })
        return BoardRowExtra(lines: steps + asks.count - 1 + running.count, rules: asks.count - 1 + (running.isEmpty ? 0 : 1))
    }
}

/// 一行卡比最矮的那种多出的：几行小字、几道发丝线。
nonisolated struct BoardRowExtra: Equatable, Sendable {
    var lines = 0
    var rules = 0

    static func most(_ all: [BoardRowExtra]) -> BoardRowExtra {
        all.max { ($0.lines, $0.rules) < ($1.lines, $1.rules) } ?? BoardRowExtra()
    }
}
