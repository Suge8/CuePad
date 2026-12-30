import CueStore
import SwiftUI

/// 总览里在跑的一件：最前面是它那家 Agent 的图标，状态填在图标里（`AgentGrain`），然后是名字，行尾是多久了，上下文快满时读数在它前面；底下一行是做到哪了（卡上的 `BoardNow`，只占一行），还没说到做到哪时写此刻的状态，行尾是哪个项目。
/// 辅助字号下一行放不下两样：项目与多久了另占一行。
/// 状态字挨着名字的那版，没有那一句的几行底下空着一截，和有的混在一起参差不齐（被说“很空”）。
/// 自己垫一块与页同色的底，两边各宽出一截（`bleed`）：长按时系统把这一行从页上拎起来，没有底就只剩字浮在影子里。
struct BoardLine: View {
    let title: String
    let pinned: Bool
    let project: Project?
    let pulse: BoardPulse
    let said: String?
    /// 他先放着的（`LaterStack`）：图标与那一句都不着色，退到在跑的后面
    var later = false
    /// 看板的窄列里一行放不下两样
    var narrow = false
    @Environment(\.palette) private var palette
    @Environment(\.rowSurface) private var surface
    @Environment(\.dynamicTypeSize) private var typeSize

    nonisolated static let height: CGFloat = 60
    static let bleed = RowMetrics.bleed
    private static let mark: CGFloat = 17

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
            if let shown = pulse.shown { AgentGrain(agent: pulse.agent, shown: shown, side: Self.mark, calm: later) }
            VStack(alignment: .leading, spacing: Spacing.hair) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                    name.lineLimit(stacks ? 2 : 1).layoutPriority(1)
                    Spacer(minLength: Spacing.tight)
                    if !stacks { vitals }
                }
                if stacks {
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                        tag
                        Spacer(minLength: 0)
                        vitals
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                    BoardNow(pulse: pulse, said: said, lines: 1, leads: true, calm: later)
                    if !stacks { tag.fixedSize() }
                }
            }
            .padding(.vertical, Spacing.tight)
        }
        .frame(maxWidth: .infinity, minHeight: Self.height, alignment: .leading)
        .padding(.horizontal, Self.bleed)
        .background(surface ?? palette.desk, in: .rect(cornerRadius: Radius.card))
        .contentShape(.rect)
    }

    private var stacks: Bool { narrow || typeSize.isAccessibilitySize }

    private var vitals: some View { BoardVitals(pulse: pulse, project: stacks ? project : nil).font(Typography.doingName) }

    @ViewBuilder private var tag: some View {
        if let project { BoardProjectTag(project: project, font: Typography.doingName, edge: stacks ? .leading : .trailing) }
    }

    private var name: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
            if pinned { BoardPin() }
            Text(verbatim: title.textGlyphs).font(Typography.doingName).foregroundStyle(later ? palette.ink3 : palette.ink2)
        }
    }
}
