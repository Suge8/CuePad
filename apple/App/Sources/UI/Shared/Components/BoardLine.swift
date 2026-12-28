import SwiftUI

/// 总览里在跑的一件：状态记号、名字、行尾是哪家 Agent 与多久了，底下一行是做到哪了（卡上的 `BoardNow`，只占一行、记号在名字那一行）；没有那一句时状态字挨着名字，不另起一行。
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
    private static let mark: CGFloat = 16

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
            if let shown = pulse.shown { StateDot(shown: shown, side: Self.mark) } else { Color.clear.frame(width: Self.mark, height: 1) }
            VStack(alignment: .leading, spacing: Spacing.hair) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                    name.lineLimit(typeSize.isAccessibilitySize ? 2 : 1).layoutPriority(1)
                    if !told { BoardWord(pulse: pulse, beside: true).font(Typography.secondary).lineLimit(1) }
                    Spacer(minLength: Spacing.tight)
                    if let session = pulse.session { AgentMark(session: session, named: false).fixedSize() }
                    if let clock = pulse.shown?.clock { TimeSpent(clock: clock).font(Typography.secondary).fixedSize() }
                }
                if told { BoardNow(pulse: pulse, said: said, marked: false) }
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
            Text(verbatim: title.textGlyphs).font(Typography.body).foregroundStyle(pulse.tier == .resting ? palette.ink2 : palette.ink)
        }
    }
}
