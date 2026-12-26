import CueStore
import SwiftUI

/// Cue 在天上举着的一张（`CueDeck`）：哪件事、等了多久，要你定的那一句写得最大，底下一颗去处。只写最先等你的那一步，整张卡是一颗钮，底下那颗只是画出来的：钮里的钮点不到。
/// 不透光：天自己就是一片网点，光压在上面分不出，换成名字前的状态记号，去处铺满一行。
struct BoardWaitGreat: View {
    let held: TaskBoard.Held
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize

    private static let mark: CGFloat = 16
    private var ask: TaskBoard.Held.Ask { held.asks[0] }

    var body: some View {
        let shown = workspace.shown(ask.agent)
        link {
            words(shown).padding(.horizontal, Spacing.part).stacked(.words)
                .background { Color.clear.paper(cornerRadius: Radius.field, lifted: true).stacked(.sheet) }
                .contentShape(.rect(cornerRadius: Radius.field))
        }
        .accessibilityLabel(Dotted(ask.agent.name(at: workspace.services.speech).title, shown.label, ask.session.awaited?.line).spoken)
        .accessibilityHint(Text("打开会话"))
        .accessibilityActions { menu }
        .completionAsks(claiming: held.item.task.id)
        .contextMenu { menu }
    }

    @ViewBuilder private var menu: some View { CardActions(card: held.item.task, opens: true, session: held.session) }

    @ViewBuilder private func link(@ViewBuilder _ card: () -> some View) -> some View {
        #if os(macOS)
        Button { open(NSApp.currentEvent?.modifierFlags.contains(.command) == true) } label: { card() }.buttonStyle(PressStyle(.card))
        #else
        if workspace.layout == .wide {
            card().gesture(SessionTap(action: open)).accessibilityElement(children: .ignore).accessibilityAddTraits(.isButton).accessibilityAction { open(false) }
        } else {
            Button { open(false) } label: { card() }.buttonStyle(PressStyle(.card))
        }
        #endif
    }

    private func open(_ beside: Bool) { workspace.openSession(ask.session.id, sessionID: ask.session.sessionID, in: beside ? .aside : .main) }

    private func words(_ shown: SessionShown) -> some View {
        // 辅助字号下一行放不下名字与等了多久，名字只剩一个字：各占一行
        let stacks = typeSize.isAccessibilitySize
        return VStack(alignment: .leading, spacing: Spacing.item) {
            (stacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Spacing.item))) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                    StateDot(shown: shown, side: Self.mark)
                    Text(verbatim: ask.agent.name(at: workspace.services.speech).title.textGlyphs).font(Typography.secondaryBold).foregroundStyle(shown.labelTint(palette))
                }
                if !stacks { Spacer(minLength: Spacing.item) }
                LiveText(style: SessionClock.Waited(since: held.session.stateSince)).font(Typography.secondary).foregroundStyle(palette.ink3).fixedSize()
            }
            .lineLimit(1)
            line(ask.session.awaited?.line ?? shown.label)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            let next = ask.next(in: workspace)
            HStack(spacing: Spacing.tight) {
                if let icon = next.icon { Image(icon).readerHidden(true) }
                Text(next.title)
            }
            .frame(maxWidth: .infinity)
            .modifier(ControlSurface(kind: next.written ? .secondary : .primary))
            .padding(.top, Spacing.item)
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
