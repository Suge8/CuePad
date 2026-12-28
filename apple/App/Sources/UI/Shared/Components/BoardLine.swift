import SwiftUI

/// 总览里的一件，在跑的与今天做完的：名字、行尾多久了，底下一行是做到哪了（`BoardSentence`），没有那一句时是状态字：行行一样高，竖着扫得下来。
/// 左边那条沿放状态记号，字从 `BoardWaitFace.gutter` 起，与上面等你的同一条左缘。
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
    private static let mark: CGFloat = 20

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Group {
                if let shown = pulse.shown {
                    StateDot(shown: shown, side: Self.mark)
                } else if finished != nil {
                    Image(.done).font(Glyph.small).foregroundStyle(palette.ink3).readerHidden(true)
                } else {
                    Color.clear.frame(height: 1)
                }
            }
            .frame(width: BoardWaitFace.gutter)
            VStack(alignment: .leading, spacing: Spacing.hair) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                    name.lineLimit(typeSize.isAccessibilitySize ? 2 : 1).layoutPriority(1)
                    Spacer(minLength: 0)
                    if let clock = pulse.shown?.clock { TimeSpent(clock: clock).fixedSize() } else if let finished { Text(verbatim: finished).foregroundStyle(palette.ink3).fixedSize() }
                }
                if let handoff = pulse.handoff { HandoffLine(handoff: handoff).foregroundStyle(palette.ink2) } else { BoardSentence(pulse: pulse, said: said, bold: Typography.secondaryBold) }
            }
            .font(Typography.secondary).lineLimit(1)
            .padding(.vertical, Spacing.item)
        }
        .padding(.trailing, Spacing.panel)
        .frame(maxWidth: .infinity, minHeight: Self.height, alignment: .leading)
        .background(surface ?? palette.desk, in: .rect(cornerRadius: Radius.card))
        .contentShape(.rect)
    }

    private var name: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
            if pinned { BoardPin() }
            Text(verbatim: title.textGlyphs).font(Typography.bodyBold).foregroundStyle(pulse.tier == .resting ? palette.ink2 : palette.ink)
        }
    }
}
