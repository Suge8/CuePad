import CueStore
import SwiftUI

/// 等你的一件占住一大块时的样子：哪件事、等了多久，要你定的那一句写得最大。整张卡点进去，不另画按钮。
/// 总览里横着翻的平放在页上，卡沿透着光（同小卡，`StateGlow`，铺得更宽）；Cue 在天上举着的叠成一摞（`CueDeck`），不透光：
/// 天自己就是一片网点，光压在上面分不出，换成名字前的状态记号。
struct BoardWaitGreat: View {
    let ask: TaskBoard.Held.Ask
    let since: Date
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.skyPage) private var sky
    @Environment(\.dynamicTypeSize) private var typeSize

    private static let reach: CGFloat = 68
    private static let mark: CGFloat = 16

    /// 它的 Mac 没开，回答先写好了，醒了就去发
    private var answered: Bool {
        guard let question = ask.session.answerableQuestion, MacUnreachable(ask.session, at: workspace.services.speech) != nil else { return false }
        return workspace.services.settings.draftAnswer(for: ask.session.id).answers(question)
    }

    var body: some View {
        let shown = workspace.shown(ask.agent)
        Group {
            if sky {
                words(shown).padding(.horizontal, Spacing.part).stacked(.words)
                    .background { Color.clear.paper(cornerRadius: Radius.field, lifted: true).stacked(.sheet) }
            } else {
                words(shown).padding(.leading, Self.reach).padding(.trailing, Spacing.panel)
                    .background { StateGlow(shown: shown, reach: Self.reach, radius: Radius.field, wide: true) }
                    .paper(cornerRadius: Radius.field)
            }
        }
        .contentShape(.rect(cornerRadius: Radius.field))
    }

    private func words(_ shown: SessionShown) -> some View {
        // 辅助字号下一行放不下名字与等了多久，名字只剩一个字：各占一行
        let stacks = typeSize.isAccessibilitySize
        return VStack(alignment: .leading, spacing: Spacing.item) {
            (stacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: sky ? Spacing.item : Spacing.glyph))) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                    if sky { StateDot(shown: shown, side: Self.mark) }
                    Text(verbatim: ask.agent.name(at: workspace.services.speech).title.textGlyphs)
                        .font(Typography.secondary).foregroundStyle(sky ? shown.labelTint(palette) : palette.ink3)
                    AgentMark(session: ask.session, font: Typography.secondary, named: false).fixedSize()
                    MacOffMark(session: ask.session)
                }
                if !stacks { if sky { Spacer(minLength: Spacing.item) } else { Text(verbatim: "·").foregroundStyle(palette.ink3) } }
                Group {
                    if answered { Text("回答已写好") } else { LiveText(style: SessionClock.Waited(since: since)) }
                }
                .font(Typography.secondary).foregroundStyle(palette.ink3).fixedSize()
            }
            .lineLimit(1)
            line(ask.session.awaited?.line ?? shown.label)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(.vertical, Spacing.panel)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// 一句话有多长就写多大：放得下写最大的一档，不然退一档；最小的一档还放不下时截末行的开头（要你定什么多半在句尾）。
    private func line(_ text: String) -> some View {
        ViewThatFits(in: .vertical) {
            Text(unwidowed: text).font(Typography.wait)
            Text(unwidowed: text).font(Typography.body).truncationMode(.head)
        }
        .foregroundStyle(palette.ink)
        .lineSpacing(Typography.lineSpacing)
        .multilineTextAlignment(.leading)
    }
}
