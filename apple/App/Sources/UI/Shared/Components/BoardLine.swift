import SwiftUI

/// 总览里的一件。在跑的两行：名字、行尾多久了，底下是做到哪了（`BoardSentence`），没有那一句时是状态字，行行一样高，竖着扫得下来；
/// 今天做完的只一行、不加粗：退到在跑的后面去。
/// 不画状态记号：在跑的有扫过那一句的光，要你管的有带色的状态字；字因此与上面等你的、底下收着的同一条左缘。
/// 自己垫一块与页同色的底：长按时系统把这一行从页上拎起来，没有底就只剩字浮在影子里。
struct BoardLine: View {
    let title: String
    let pinned: Bool
    let pulse: BoardPulse
    let said: String?
    /// 做完的：几时做完的
    var finished: String?
    @Environment(\.palette) private var palette
    @Environment(\.rowSurface) private var surface
    @Environment(\.dynamicTypeSize) private var typeSize

    nonisolated static let height: CGFloat = 60
    nonisolated static let doneHeight: CGFloat = 40

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.hair) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                name.lineLimit(typeSize.isAccessibilitySize ? 2 : 1).layoutPriority(1)
                Spacer(minLength: 0)
                if let clock = pulse.shown?.clock { TimeSpent(clock: clock).fixedSize() } else if let finished { Text(verbatim: finished).foregroundStyle(palette.ink3).fixedSize() }
            }
            if finished == nil {
                if let handoff = pulse.handoff { HandoffLine(handoff: handoff).foregroundStyle(palette.ink2) } else { BoardSentence(pulse: pulse, said: said, bold: Typography.secondaryBold) }
            }
        }
        .font(Typography.secondary).lineLimit(1)
        .padding(.vertical, Spacing.item).padding(.horizontal, Spacing.block)
        .frame(maxWidth: .infinity, minHeight: finished == nil ? Self.height : Self.doneHeight, alignment: .leading)
        .background(surface ?? palette.desk, in: .rect(cornerRadius: Radius.card))
        .contentShape(.rect)
    }

    private var name: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
            if pinned { BoardPin() }
            Text(verbatim: title.textGlyphs).font(finished == nil ? Typography.bodyBold : Typography.body).foregroundStyle(finished != nil || pulse.tier == .resting ? palette.ink2 : palette.ink)
        }
    }
}
