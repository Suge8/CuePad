import CueStore
import SwiftUI

/// 在跑几个、共几个。会话行、在跑时的角色旁、没有角色时对话末尾的那一行，同一个读数
struct SubagentCount: View {
    let summary: SubagentSummary
    @Environment(\.palette) private var palette

    var body: some View {
        let running = Text("\(summary.running)").foregroundStyle(summary.running > 0 ? palette.signature : palette.ink2).emphasis(.bold)
        Text("\(Image(.relay))\u{2009}\(running)/\(summary.total)")
            .foregroundStyle(palette.ink2)
            .accessibilityLabel(summary.spoken)
    }
}

/// 读数当开合钮用的样子：有失败的跟一个红的个数，末尾是开合的箭头。点开的名册是 `SubagentRoster`。
/// 整行都接点按，看得出能点的是它：指针停在那一行上时（`hovered`）它垫上悬停底
struct SubagentReadout: View {
    let summary: SubagentSummary
    let open: Bool
    let hovered: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
            SubagentCount(summary: summary).rollingCount(summary.running)
            if summary.failed > 0 {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.hair) {
                    Image(.failure)
                    Text(verbatim: "\(summary.failed)").rollingCount(summary.failed)
                }
                .foregroundStyle(palette.failure)
            }
            DisclosureChevron(open: open)
        }
        .font(Typography.caption).lineLimit(1).fixedSize()
        .pressWords(lit: hovered)
    }
}

struct SubagentRoster: View {
    let agents: [SubagentState]
    @Environment(\.palette) private var palette

    var body: some View {
        NoteThread { ForEach(agents.identified, id: \.id) { row($0.agent).padding(.vertical, Spacing.hair) } }
    }

    private func row(_ agent: SubagentState) -> some View {
        VStack(alignment: .leading, spacing: Spacing.hair) {
            HStack(spacing: Note.spacing) {
                StateSign(shown: agent.shown, side: 12).noteGlyph()
                MetaLine(alignment: .center, spacing: Note.spacing, gap: Spacing.item) {
                    Text("\(Text(agent.name).foregroundStyle(palette.ink2)) \(agent.role)\(agent.model.map { model in Text("\(Dotted.separator)\(BrandMark.label(.model(reference: model), ModelName.short(model)))") } ?? Text(verbatim: ""))")
                        .foregroundStyle(palette.ink3)
                } meta: {
                    if let clock = SubagentClock(agent) { Elapsed(clock: clock) }
                }
            }
            .font(Typography.caption)
            Text("\(Text(agent.label).foregroundStyle(agent.shown.labelTint(palette)))\(Text(agent.action.isEmpty ? "" : "\(Dotted.separator)\(agent.action)").foregroundStyle(palette.ink3))")
                .font(Typography.caption)
                .lineLimit(agent.isRunning ? 1 : nil).truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .noteGlyph(.indent)
                .accessibilityLabel(Dotted(agent.label, agent.action).spoken)
        }
        .accessibilityElement(children: .combine)
        .transition(.opacity)
    }

    private struct Elapsed: View {
        let clock: SubagentClock
        @Environment(\.palette) private var palette

        var body: some View {
            Group {
                switch clock {
                case .running(let running): LiveText(style: running.live(.list))
                case .took: Text(clock.text(now: .now))
                }
            }
            .font(Typography.caption).foregroundStyle(palette.ink3)
        }
    }
}
