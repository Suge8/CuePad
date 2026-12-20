import CueStore
import SwiftUI

struct BoardWaitCard: View {
    let held: TaskBoard.Held
    let project: Project?
    @Environment(Workspace.self) private var workspace
    @Environment(\.boardRow) private var row

    var body: some View {
        link {
            VStack(alignment: .leading, spacing: BoardCardMetrics.footGap) {
                BoardWaitFace(held: held, shown: shown, ask: ask).frame(maxHeight: row ? .infinity : nil, alignment: .top)
                BoardWaitFoot(held: held, project: project)
            }
            .padding(.vertical, BoardCardMetrics.pad).boardCard(.waiting)
        }
        .contextMenu { menu }
        .boardDim(project: held.project)
    }

    private var shown: SessionShown { workspace.shown(held.agent) }

    private var spoken: String {
        let name = held.agent.name(at: workspace.services.speech)
        return Dotted(name.title, name.step, shown.label, ask).spoken
    }

    private func link(@ViewBuilder _ label: () -> some View) -> some View {
        let label = label()
        return BoardLink(to: held.session) {
            #if os(macOS)
            Moments(next: SessionClock.Waited(since: held.session.stateSince).discreteInput(after:)) { now in label.help(tip(at: now)) }
            #else
            label
            #endif
        }
        .accessibilityLabel(spoken)
        .accessibilityActions { menu }
        .completionAsks(claiming: held.item?.task.id)
    }

    private var ask: String? {
        held.deciding ? SessionProgress.firstLine(held.session.question?.displayText ?? held.session.detail) : SessionProgress.firstSentence(held.session.lastReply)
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
        Dotted(
            workspace.catalog?.project(held.project)?.shownName, held.deciding ? held.session.asked.line : shown.label,
            SessionClock.Waited(since: held.session.stateSince).format(now)
        ).visible
    }
    #endif
}

private struct BoardWaitFace: View {
    let held: TaskBoard.Held
    let shown: SessionShown
    let ask: String?
    @Environment(Workspace.self) private var workspace
    @Environment(\.boardRow) private var row
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: BoardCardMetrics.footGap) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
                    if held.item?.task.isPinned == true { BoardPin() }
                    BoardCardTitle(held.agent.name(at: workspace.services.speech)).foregroundStyle(palette.ink)
                }
                .font(Typography.bodyStrong).frame(maxWidth: .infinity, alignment: .leading)
                AgentMark(session: held.session, font: TaskMetrics.caption, named: false)
            }
            Text(line).font(TaskMetrics.caption).foregroundStyle(palette.ink2)
                .lineLimit(row ? 1 : Self.lines).multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    private var line: AttributedString {
        var status = AttributedString(shown.label)
        status.font = TaskMetrics.captionBold
        status.foregroundColor = palette.waiting
        guard let ask else { return status }
        return status + AttributedString("  " + ask)
    }

    private static let lines = 2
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
