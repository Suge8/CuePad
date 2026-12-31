import CueStore
import SwiftUI

/// 一处源头断了、要他动手的一张卡（`Outage`）：排在等你的最前面，写要他做的那件事；停了几条都只有这一张，停着的那几条留在进行中、褪了色。
/// 各处的样子跟着旁边那张等你的卡（`BoardWaitCard`、`RailWaitCard`）。点一下做的见 `Workspace.enter(_:)`。
struct OutageCard: View {
    enum Look: Equatable {
        case column, rail, held
        case lead(alone: Bool)
    }

    let outage: Outage
    let look: Look
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.afloat) private var afloat

    private static let asking = SessionShown(status: .asking)

    var body: some View {
        Button { workspace.enter(outage) } label: { face }
            .buttonStyle(PressStyle(.card))
            .accessibilityElement(children: .ignore).accessibilityAddTraits(.isButton)
            .accessibilityLabel(Dotted(title, stopped).spoken)
    }

    @ViewBuilder private var face: some View {
        switch look {
        case .column:
            small(Typography.bodyStrong, TaskMetrics.caption, gap: BoardCardMetrics.footGap)
                .padding(.vertical, BoardCardMetrics.pad).padding(.bottom, BoardCardMetrics.shore).padding(.horizontal, TaskMetrics.cardPadding)
                .waves(Self.asking, of: tide, radius: Radius.card, depth: BoardCardMetrics.waves)
                .paper(cornerRadius: Radius.card).contentShape(.rect(cornerRadius: Radius.card))
        case .rail:
            small(Typography.railTitle, Typography.railNote, gap: RailWaitCard.gap)
                .railWaitWaves(Self.asking, of: tide)
                .modifier(CardSurface(afloat: afloat)).pressFace(.rect(cornerRadius: Radius.card))
                .padding(.horizontal, -RailWaitCard.outset(afloat))
        case .lead(let alone):
            large(Typography.lead)
                .padding(Spacing.panel).padding(.bottom, (alone ? BoardWaitTile.Room.whole : .lead).shore)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .waves(Self.asking, of: tide, radius: Radius.field, depth: (alone ? BoardWaitTile.Room.whole : .lead).depth)
                .paper(cornerRadius: Radius.field).contentShape(.rect(cornerRadius: Radius.field))
        case .held:
            large(Typography.wait)
                .padding(.vertical, Spacing.panel).padding(.horizontal, Spacing.part)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .stacked(.words)
                .background { Color.clear.paper(cornerRadius: Radius.field, lifted: true).stacked(.sheet) }
                .contentShape(.rect(cornerRadius: Radius.field))
        }
    }

    private func small(_ name: Font, _ note: Font, gap: CGFloat) -> some View {
        let title = Text(verbatim: title).font(name).emphasis(.regular).foregroundStyle(palette.ink)
        let stopped = Text(verbatim: stopped).foregroundStyle(palette.ink2).lineLimit(1)
        // 要他做的那件事写全：一行放不下时让时间挪到下一行，还放不下就折行
        return ViewThatFits(in: .horizontal) {
            VStack(alignment: .leading, spacing: gap) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                    title.fixedSize()
                    Spacer(minLength: 0)
                    since
                }
                stopped.frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: gap) {
                Text(unwidowed: self.title).font(name).emphasis(.regular).foregroundStyle(palette.ink).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                    stopped.frame(maxWidth: .infinity, alignment: .leading)
                    since
                }
            }
        }
        .font(note)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func large(_ line: Font) -> some View {
        VStack(alignment: .leading, spacing: Spacing.item) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                if look == .held { AgentGrain(agent: agent, shown: Self.asking, side: 16) }
                Text(verbatim: stopped).foregroundStyle(look == .held ? palette.waiting : palette.ink2).frame(maxWidth: .infinity, alignment: .leading)
                since
            }
            .font(Typography.secondary).lineLimit(1)
            Text(unwidowed: title).font(line).foregroundStyle(palette.ink).multilineTextAlignment(.leading)
        }
    }

    private var since: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.glyph) {
            if look != .held, let mark = agent.known?.mark { Text(mark.image).foregroundStyle(palette.ink3) }
            TimeSpent(clock: .waiting(since: outage.since))
        }
        .fixedSize()
    }

    private var agent: Open<AgentKind> { Open(rawValue: outage.fault.source.agent) }
    private var title: String { outage.fault.request }
    /// 只停了一条时写是哪件
    private var stopped: String {
        guard let first = outage.sessions.first else { return workspace.cue.name }
        guard outage.sessions.count == 1 else { return String(localized: "停了 \(outage.sessions.count) 件") }
        return workspace.services.sessionFeed.live.first { $0.id == first.id }?.name(at: workspace.services.speech).title ?? first.title
    }

    /// 几张卡的浪各从各的一刻起
    private var tide: UUID { outage.sessions.first?.id ?? CueProfile.recordID }
}
