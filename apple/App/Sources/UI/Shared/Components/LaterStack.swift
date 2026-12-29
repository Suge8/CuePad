import CueStore
import SwiftUI

/// 等你的最后一段：他先放着的几件。收着只有「稍后」与几件，点开就地摊开；行同「进行中」的一行（`BoardLine`），不着色。
struct LaterStack: View {
    let held: [TaskBoard.Held]
    @State private var open = false
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @ScaledMetric(relativeTo: .footnote) private var roomy = BoardCardMetrics.roomy

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.tight) {
            Button { withAnimation(Motion.nudge ?? Motion.fade) { open.toggle() } } label: {
                HStack(spacing: Spacing.glyph) {
                    SectionHeader("稍后", level: .rail, count: held.count)
                    Chevron(.expand).foregroundStyle(palette.ink3).rotationEffect(.degrees(open ? 180 : 0))
                }
                .frame(minHeight: Spacing.part)
                .contentShape(.rect.inset(by: -Spacing.item))
            }
            .buttonStyle(PressStyle(.inline))
            .accessibilityValue(open ? Text("已展开") : Text("已折叠"))
            if open {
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
