import CueStore
import SwiftUI

/// 等你的一件占住一大块时的样子：上面一行左边是哪件事，右边是哪家 Agent、等了多久；底下要你定的那一句写得最大。整张卡点进去，不另画按钮。
/// 总览里横着翻的平放在页上，底下是状态色的浪，细颗粒画的（`StateGrain`），让开卡上的字；Cue 在天上举着的叠成一摞（`CueDeck`），没有颗粒：
/// 天自己就是一片网点，压在上面分不出，状态填在名字前面的 Agent 图标里。
struct BoardWaitGreat: View {
    let ask: TaskBoard.Held.Ask
    let since: Date
    let project: Project?
    @State private var tag: CGFloat = 0
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.skyPage) private var sky
    @Environment(\.dynamicTypeSize) private var typeSize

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
                words(shown).padding(.horizontal, Spacing.panel)
                    .waves(shown, of: ask.session.id, radius: Radius.field).paper(cornerRadius: Radius.field)
            }
        }
        .contentShape(.rect(cornerRadius: Radius.field))
    }

    private func words(_ shown: SessionShown) -> some View {
        // 辅助字号下一行放不下名字与等了多久，名字只剩一个字：各占一行
        let stacks = typeSize.isAccessibilitySize
        return VStack(alignment: .leading, spacing: Spacing.item) {
            (stacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Spacing.group))) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                    if sky { AgentGrain(agent: ask.session.agent, shown: shown, side: Self.mark) }
                    Text(verbatim: ask.agent.name(at: workspace.services.speech).title.textGlyphs)
                        .font(Typography.secondary).foregroundStyle(sky ? shown.labelTint(palette) : palette.ink3)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                    MacOffMark(session: ask.session)
                    if !sky { AgentMark(session: ask.session, font: Typography.secondary, named: false) }
                    Group {
                        if answered { Text("回答已写好") } else if sky { LiveText(style: SessionClock.Waited(since: since)) } else { TimeSpent(clock: .waiting(since: since)) }
                    }
                    .font(Typography.secondary).foregroundStyle(palette.ink3)
                }
                .fixedSize()
            }
            .lineLimit(1)
            line(ask.session.awaited?.line ?? Dotted(shown.label, shown.undelivered?.text).visible)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if stacks, let named { projectTag(named).frame(maxWidth: .infinity, alignment: .trailing) }
        }
        .padding(.vertical, Spacing.panel)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// 天上举着的那一摞不写项目
    private var named: Project? { sky ? nil : project }

    private func projectTag(_ project: Project) -> some View { BoardProjectTag(project: project, font: Typography.secondary, edge: .trailing).fixedSize() }

    /// 项目写在末行的右头。句尾接一块看不见的、和它一样宽的空：只有末行给它让开，别的行照样排满；截开头时这块空也留得住。
    private func signed(_ text: String, font: Font) -> some View {
        let beside = typeSize.isAccessibilitySize ? nil : named, words = Text(unwidowed: text)
        return (beside == nil ? words : Text("\(words) \(Text(Image(size: CGSize(width: tag, height: 1)) { _ in }))"))
            .font(font)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .trailingLastTextBaseline) {
                if let beside { projectTag(beside).onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tag = $0 } }
            }
    }

    /// 一句话有多长就写多大：放得下写最大的一档，不然退一档；最小的一档还放不下时截末行的开头（要你定什么多半在句尾）。
    private func line(_ text: String) -> some View {
        ViewThatFits(in: .vertical) {
            signed(text, font: Typography.wait)
            signed(text, font: Typography.body).truncationMode(.head)
        }
        .foregroundStyle(palette.ink)
        .lineSpacing(Typography.lineSpacing)
        .multilineTextAlignment(.leading)
    }
}
