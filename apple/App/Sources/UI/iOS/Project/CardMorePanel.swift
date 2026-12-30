#if os(iOS)
import CueStore
import SwiftUI

nonisolated struct CardMoreRequest: Identifiable, Equatable {
    let card: Card
    let source: BubbleSource
    var id: UUID { card.id }
}

struct CardMoreSlot: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        @Bindable var workspace = workspace
        Color.clear
            .panel(item: $workspace.moreCard, style: .bubble(workspace.moreCard?.source ?? .unanchored, width: .fixed(BubblePlacement.maxWidth))) { CardMorePanel(card: $0.card) }
    }
}

private struct CardMorePanel: View {
    let card: Card
    @State private var moving = false
    @Environment(Workspace.self) private var workspace
    @Environment(\.closePanel) private var close
    @Environment(\.palette) private var palette
    @ScaledMetric(relativeTo: .body) private var glyph: CGFloat = 15

    var body: some View {
        ScrollView {
            TurnStack {
                if moving {
                    projects.transition(Motion.turn(from: .trailing))
                } else {
                    actions.transition(Motion.turn(from: .leading))
                }
            }
            .padding(.bottom, Spacing.item)
        }
        .scrollBounceBehavior(.basedOnSize)
        .clipped()
        .debugCyclesTurn { flip(!moving) }
    }

    private func flip(_ to: Bool) {
        withAnimation(Motion.nudge) { moving = to }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(card.title).font(Typography.secondaryBold).foregroundStyle(palette.ink).lineLimit(2)
                .padding(.horizontal, Spacing.page).padding(.top, Spacing.group).padding(.bottom, Spacing.tight)
            // 删除就在左滑出来的那一排里，这里不再写一遍
            ForEach(CardMenu.sections(for: card, at: workspace.place(of: card)).flatMap { $0 }.filter { $0 != .trash }, id: \.self) { item in
                if let run = item.run(on: card, in: workspace) {
                    Button {
                        close()
                        run()
                    } label: {
                        LinkRow(title: Text(verbatim: String(localized: item.title)), chevron: false) { Image(item.icon) }
                    }
                    .buttonStyle(.row)
                }
            }
            if card.parentID == nil {
                let move = CardMenu.Item.move
                let here = workspace.catalog?.project(card.projectID)?.shownName
                Button { flip(true) } label: {
                    LinkRow(title: Text("移到项目"), value: here.map { Text(verbatim: $0) }) { Image(move.icon) }
                }
                .buttonStyle(.row)
            }
        }
    }

    private var projects: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { flip(false) } label: {
                HStack(spacing: Spacing.glyph) {
                    Chevron(.back).foregroundStyle(palette.ink2)
                    Text("移到项目").font(Typography.secondaryBold).foregroundStyle(palette.ink)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Spacing.page).frame(minHeight: RowMetrics.height).contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("返回")
            ForEach(workspace.catalog?.projects ?? []) { project in
                let here = project.id == card.projectID
                Button {
                    close()
                    let id = card.id
                    workspace.move(id, to: .top(project: project.id), after: nil)
                } label: {
                    LinkRow(title: Text(project.shownName), chevron: false) {
                        ProjectGlyph(project: project, size: glyph)
                    } trailing: {
                        if here { Image(.complete).font(Typography.metaBold).foregroundStyle(palette.ink3) }
                    }
                }
                .buttonStyle(.row)
                .disabled(here)
                .accessibilityAddTraits(here ? .isSelected : [])
            }
        }
    }
}
#endif
