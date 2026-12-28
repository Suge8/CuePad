import CueStore
import SwiftUI

/// 总览里的一件。左边一格放状态小样（做完的是一个勾）；在跑的两行：名字、行尾是哪个项目哪家 Agent、多久了，底下整行是做到哪了（`BoardSentence`，没有那一句时是状态字），
/// 行行一样高，竖着扫得下来；今天做完的只一行。
/// 自己垫一块与页同色的底：长按时系统把这一行从页上拎起来，没有底就只剩字浮在影子里。
struct BoardLine: View {
    let title: String
    let pinned: Bool
    let pulse: BoardPulse
    let said: String?
    let project: Project?
    /// 做完的：几时做完的
    var finished: String?
    @Environment(\.palette) private var palette
    @Environment(\.rowSurface) private var surface
    @Environment(\.dynamicTypeSize) private var typeSize

    nonisolated static let height: CGFloat = 60
    nonisolated static let doneHeight: CGFloat = 40
    /// 左边那一格：小样加它与字的空
    static let gutter: CGFloat = 28
    private static let mark: CGFloat = 18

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
            .frame(width: Self.gutter, alignment: .leading)
            VStack(alignment: .leading, spacing: Spacing.tight) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                    name.lineLimit(typeSize.isAccessibilitySize ? 2 : 1).layoutPriority(1)
                    Spacer(minLength: 0)
                    if finished == nil {
                        if let project { ProjectGlyph(project: project, size: TaskMetrics.cardGlyph).padding(.horizontal, -ProjectGlyph.margin / 2) }
                        if let session = pulse.session { AgentMark(session: session, named: false).fixedSize() }
                    }
                    if let clock = pulse.shown?.clock { TimeSpent(clock: clock).fixedSize() } else if let finished { Text(verbatim: finished).foregroundStyle(palette.ink3).fixedSize() }
                }
                if finished == nil {
                    Group {
                        if let handoff = pulse.handoff { HandoffLine(handoff: handoff).foregroundStyle(palette.ink3) } else { BoardSentence(pulse: pulse, said: said) }
                    }
                    .font(Typography.secondary)
                }
            }
        }
        .font(Typography.meta).lineLimit(1)
        .padding(.vertical, Spacing.item).padding(.horizontal, Spacing.block)
        .frame(maxWidth: .infinity, minHeight: finished == nil ? Self.height : Self.doneHeight, alignment: .leading)
        .background(surface ?? palette.desk, in: .rect(cornerRadius: Radius.card))
        .contentShape(.rect)
    }

    private var name: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
            if pinned { BoardPin() }
            Text(verbatim: title.textGlyphs).font(Typography.body).foregroundStyle(finished != nil || pulse.tier == .resting ? palette.ink2 : palette.ink)
        }
    }
}
