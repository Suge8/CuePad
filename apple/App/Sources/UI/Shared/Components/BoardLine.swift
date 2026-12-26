import SwiftUI

/// 总览里在跑的一行：状态记号、名字、此刻在做什么，行尾是多久了；最大几档字号下名字自己占一行，其余在它下面。要你管的（没能送达、出错）状态字带色，平时的不抢名字。
/// 自己垫一块与页同色的底，两边各宽出一截（`bleed`）：长按时系统把这一行从页上拎起来，没有底就只剩字浮在影子里。
struct BoardLine: View {
    let title: String
    let pinned: Bool
    let pulse: BoardPulse
    @Environment(\.palette) private var palette
    @Environment(\.rowSurface) private var surface
    @Environment(\.dynamicTypeSize) private var typeSize

    nonisolated static let height: CGFloat = 44
    static let bleed = RowMetrics.bleed
    private static let mark: CGFloat = 16

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
            if let shown = pulse.shown { StateDot(shown: shown, side: Self.mark) } else { Color.clear.frame(width: Self.mark, height: 1) }
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Spacing.hair) {
                    name.lineLimit(2)
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.item) { word; clock }
                }
                .padding(.vertical, Spacing.tight)
            } else {
                name.layoutPriority(1)
                FlooredWidth(floor: 80) { word }
                Spacer(minLength: Spacing.tight)
                clock
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, minHeight: Self.height, alignment: .leading)
        .padding(.horizontal, Self.bleed)
        .background(surface ?? palette.desk, in: .rect(cornerRadius: Radius.card))
        .contentShape(.rect)
    }

    private var name: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
            if pinned { BoardPin() }
            Text(verbatim: title.textGlyphs).font(Typography.bodyBold).foregroundStyle(pulse.tier == .resting ? palette.ink2 : palette.ink)
        }
    }

    private var word: some View {
        Group {
            if case .context(let meter) = pulse.word {
                ContextFact(meter: meter)
            } else if let shown = pulse.shown, !shown.isOffline {
                Text(shown.label).foregroundStyle(pulse.speaks ? pulse.tint(palette) : palette.ink3)
            }
        }
        .font(Typography.secondary)
    }

    @ViewBuilder private var clock: some View {
        if let clock = pulse.shown?.clock { TimeSpent(clock: clock).font(Typography.secondary).fixedSize() }
    }
}
