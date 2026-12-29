import SwiftUI

/// 总览里在跑的一件：最前面是它那家 Agent 的图标，状态填在图标里（`AgentGrain`），然后是名字，行尾是多久了；底下一行是做到哪了（卡上的 `BoardNow`，只占一行），上下文快满时读数在这一行的行尾；没有那一句时状态字挨着名字，不另起一行。
/// 自己垫一块与页同色的底，两边各宽出一截（`bleed`）：长按时系统把这一行从页上拎起来，没有底就只剩字浮在影子里。
struct BoardLine: View {
    let title: String
    let pinned: Bool
    let pulse: BoardPulse
    let said: String?
    @Environment(\.palette) private var palette
    @Environment(\.rowSurface) private var surface
    @Environment(\.dynamicTypeSize) private var typeSize

    nonisolated static let height: CGFloat = 60
    static let bleed = RowMetrics.bleed
    private static let mark: CGFloat = 17

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
            if let shown = pulse.shown, let session = pulse.session {
                AgentGrain(agent: session.agent, shown: shown, side: Self.mark)
            } else {
                Color.clear.frame(width: Self.mark, height: 1)
            }
            VStack(alignment: .leading, spacing: Spacing.hair) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                    name.lineLimit(typeSize.isAccessibilitySize ? 2 : 1).layoutPriority(1)
                    if !told { BoardWord(pulse: pulse, beside: true).font(Typography.doingName).lineLimit(1) }
                    Spacer(minLength: Spacing.tight)
                    if let clock = pulse.shown?.clock { TimeSpent(clock: clock).font(Typography.doingName).fixedSize() }
                }
                if told || pulse.fullContext != nil {
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        if told { BoardNow(pulse: pulse, said: said, lines: 1, leads: true) } else { Spacer(minLength: 0) }
                        BoardMeter(meter: pulse.fullContext, gap: .leading).font(Typography.doingName)
                    }
                }
            }
            .padding(.vertical, Spacing.tight)
        }
        .frame(maxWidth: .infinity, minHeight: Self.height, alignment: .leading)
        .padding(.horizontal, Self.bleed)
        .background(surface ?? palette.desk, in: .rect(cornerRadius: Radius.card))
        .contentShape(.rect)
    }

    private var told: Bool { said != nil || pulse.handoff != nil }

    private var name: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
            if pinned { BoardPin() }
            Text(verbatim: title.textGlyphs).font(Typography.doingName).foregroundStyle(palette.ink2)
        }
    }
}
