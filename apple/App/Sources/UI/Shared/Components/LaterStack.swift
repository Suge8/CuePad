import CueStore
import SwiftUI

/// 等你的最后一段：他先放着的几件。收着只有「稍后」与几件，点开就地摊开；行同「进行中」的一行（`BoardLine`），不着色。
struct LaterStack<Lead: View>: View {
    let held: [TaskBoard.Held]
    /// 与「稍后」排在同一行、在它前面的
    @ViewBuilder var lead: Lead
    @State private var open = false
    @Environment(Workspace.self) private var workspace
    @ScaledMetric(relativeTo: .footnote) private var roomy = BoardCardMetrics.roomy

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.tight) {
            HStack(spacing: Spacing.block) {
                lead
                if !held.isEmpty { toggle }
            }
            if open, !held.isEmpty {
                VStack(spacing: 0) {
                    ForEach(held) { item in
                        row(item)
                            .boardFlight(item.id, flies: false).benchSpot(item.id)
                            .boardDraggable(.task(item.item.id), flight: item.id, session: item.session.sessionID)
                    }
                }
                .padding(.horizontal, -BoardLine.bleed)
                .transition(Motion.appear)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var toggle: some View {
        Button { withAnimation(Motion.nudge ?? Motion.fade) { open.toggle() } } label: {
            HStack(spacing: Spacing.glyph) {
                SectionHeader("稍后", level: .rail, count: held.count)
                OpenChevron(open: open)
            }
            .frame(minHeight: Spacing.part)
            .contentShape(.rect.inset(by: -Spacing.item))
        }
        .buttonStyle(PressStyle(.inline))
        .accessibilityValue(open ? Text("已展开") : Text("已折叠"))
    }

    private func row(_ held: TaskBoard.Held) -> some View {
        BoardLink(to: held.session, role: .part) {
            ViewThatFits(in: .horizontal) {
                line(held, narrow: false).frame(minWidth: roomy, idealWidth: roomy, maxWidth: .infinity)
                line(held, narrow: true)
            }
        }
        .contextMenu { CardActions(card: held.item.task, session: held.session) }
        .boardDim(project: held.project)
    }

    private func line(_ held: TaskBoard.Held, narrow: Bool) -> some View {
        BoardLine(
            title: held.agent.name(at: workspace.services.speech).title, pinned: false, project: workspace.named(held.item.project),
            pulse: workspace.derivedPulse(held.agent), said: held.session.awaited?.line, later: true, narrow: narrow)
    }
}

extension LaterStack where Lead == EmptyView {
    init(held: [TaskBoard.Held]) { self.init(held: held) {} }
}
