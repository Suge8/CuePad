import CueStore
import SwiftUI

/// Cue 在天上举着的一件，叠成一摞（`CueDeck`）：哪件事、等了多久，要你定的那一句写得最大，底下一颗去处铺满一行。整张卡是一颗钮，底下那颗只是画出来的：钮里的钮点不到。
/// 不透光：天自己就是一片网点，光压在上面分不出，换成名字前的状态记号。
struct BoardWaitGreat: View {
    let ask: TaskBoard.Held.Ask
    let since: Date
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize

    private static let mark: CGFloat = 16

    var body: some View {
        words(workspace.shown(ask.agent)).padding(.horizontal, Spacing.part).stacked(.words)
            .background { Color.clear.paper(cornerRadius: Radius.field, lifted: true).stacked(.sheet) }
            .contentShape(.rect(cornerRadius: Radius.field))
    }

    private func words(_ shown: SessionShown) -> some View {
        // 辅助字号下一行放不下名字与等了多久，名字只剩一个字：各占一行
        let stacks = typeSize.isAccessibilitySize
        return VStack(alignment: .leading, spacing: Spacing.item) {
            (stacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Spacing.item))) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                    StateDot(shown: shown, side: Self.mark)
                    Text(verbatim: ask.agent.name(at: workspace.services.speech).title.textGlyphs)
                        .font(Typography.secondaryBold).foregroundStyle(shown.labelTint(palette))
                }
                if !stacks { Spacer(minLength: Spacing.item) }
                LiveText(style: SessionClock.Waited(since: since)).font(Typography.secondary).foregroundStyle(palette.ink3).fixedSize()
            }
            .lineLimit(1)
            line(ask.session.awaited?.line ?? shown.label)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            BoardWaitStep(session: ask.session, wide: true).padding(.top, Spacing.item)
        }
        .padding(.vertical, Spacing.panel)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// 一句话有多长就写多大：放得下写最大的一档，不然退一档；最小的一档还放不下时截末行的开头（要你定什么多半在句尾）。
    private func line(_ text: String) -> some View {
        ViewThatFits(in: .vertical) {
            Text(unwidowed: text).font(Typography.ask)
            Text(unwidowed: text).font(Typography.title)
            Text(unwidowed: text).font(Typography.bodyStrong).truncationMode(.head)
        }
        .foregroundStyle(palette.ink)
        .lineSpacing(Typography.lineSpacing)
        .multilineTextAlignment(.leading)
    }
}

/// 等你的卡底下那颗去处，画出来的：卡本身是钮。它的 Mac 没开时回答发不出去，先写好；写好了的等它醒来，醒了就去发。
struct BoardWaitStep: View {
    let session: SessionState
    var wide = false
    @Environment(Workspace.self) private var workspace

    private static let least: CGFloat = 76

    private var step: (title: LocalizedStringResource, icon: Icon?, kind: ControlButtonStyle.Kind) {
        guard let question = session.answerableQuestion else { return ("查看", nil, .primary) }
        let written = workspace.services.settings.draftAnswer(for: session.id).answers(question)
        guard MacUnreachable(session, at: workspace.services.speech) != nil else { return (written ? "发送" : "回答", nil, .primary) }
        return (written ? "回答已写好" : "先写回答", .mac, written ? .secondary : .primary)
    }

    var body: some View {
        let step = step
        HStack(spacing: Spacing.tight) {
            if let icon = step.icon { Image(icon).readerHidden(true) }
            Text(step.title)
        }
        .frame(maxWidth: wide ? .infinity : nil).frame(minWidth: Self.least)
        .modifier(ControlSurface(kind: step.kind))
    }
}
