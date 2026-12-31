import CueStore
import SwiftUI

/// Cue 在天上举着的一张（`CueDeck`）：上面一行左边是哪件事，右边等了多久；底下要你定的那一句写得最大。整张卡点进去，不另画按钮。
/// 没有颗粒：天自己就是一片颗粒，压在上面分不出，状态填在名字前面的 Agent 图标里；也不写项目。
struct BoardWaitGreat: View {
    let ask: TaskBoard.Held.Ask
    let since: Date
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize

    private static let mark: CGFloat = 16

    var body: some View {
        let shown = workspace.shown(ask.agent)
        // 辅助字号下一行放不下名字与等了多久，名字只剩一个字：各占一行
        let stacks = typeSize.isAccessibilitySize
        VStack(alignment: .leading, spacing: Spacing.item) {
            (stacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Spacing.group))) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                    AgentGrain(agent: ask.session.agent, shown: shown, side: Self.mark)
                    Text(verbatim: ask.agent.name(at: workspace.services.speech).title.textGlyphs)
                        .font(Typography.secondary).foregroundStyle(shown.labelTint(palette))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                    // 这一页没有别处写是哪台；Cue 自己也睡着时，它睡着就是了
                    if let away = shown.away, !workspace.cue.asleep { AwayGlyph(remoteOff: away.remoteOff, side: Self.mark + 2).iconLabel(away.title) }
                    Group {
                        if workspace.answered(ask) { Text("回答已写好") } else { LiveText(style: SessionClock.Waited(since: since)) }
                    }
                    .font(Typography.secondary).foregroundStyle(palette.ink3)
                }
                .fixedSize()
            }
            .lineLimit(1)
            line(ask.line(shown)).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(.vertical, Spacing.panel).padding(.horizontal, Spacing.part)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .stacked(.words)
        .background { Color.clear.paper(cornerRadius: Radius.field, lifted: true).stacked(.sheet) }
        .contentShape(.rect(cornerRadius: Radius.field))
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

extension TaskBoard.Held.Ask {
    /// 要他定的那一句；没有话可写的写状态
    func line(_ shown: SessionShown) -> String { session.awaited?.line ?? Dotted(shown.label, shown.undelivered?.text).visible }
}

extension Workspace {
    /// 它的 Mac 没开，回答先写好了，醒了就去发
    func answered(_ ask: TaskBoard.Held.Ask) -> Bool {
        guard let question = ask.session.answerableQuestion, shown(ask.agent).away != nil else { return false }
        return services.settings.draftAnswer(for: ask.session.id).answers(question)
    }
}
