import CueStore
import SwiftUI

/// 要你定的：一件任务一份，它在问你的每一步各一条，还在跑的别的步骤跟在后面。最先等你的在最上。
struct BoardWaiting: View {
    let board: TaskBoard

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(board.held) { BoardHeld(held: $0) }
        }
        .boardArea(.waiting, on: board)
    }
}

struct BoardHeld: View {
    let held: TaskBoard.Held
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let title = held.agent.name(at: workspace.services.speech).title, task = held.item.task
        VStack(alignment: .leading, spacing: 0) {
            ForEach(held.asks) { BoardAsk(ask: $0, project: held.project, pinned: task.isPinned) }
            ForEach(held.running, id: \.state.sessionID) { BoardStepLine(agent: $0) }
        }
        .boardMenu(title: title) { CardActions(card: task, opens: true, session: held.session) }
        .boardCard(held.item, in: .waiting, session: held.session)
    }
}

/// 在等你的一步：上面一行小字是哪件事、等了多久，要你定的那一句写得最大；几个字答得完的当场答，别的点进去。
private struct BoardAsk: View {
    let ask: TaskBoard.Held.Ask
    let project: UUID
    let pinned: Bool
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.boardMetrics) private var metrics

    var body: some View {
        let shown = workspace.shown(ask.agent), name = ask.agent.name(at: workspace.services.speech), session = ask.session
        let question = MacUnreachable(session, at: workspace.services.speech) == nil ? ask.quick : nil
        // 当场答的，写的是原题（同会话页，`WaitAnswer`），一个字不改、一截不省：摘成一句话时去了标记，命令里的 *、` 没了，批准的就不是看到的那条
        let line = question?.text ?? session.awaited?.line ?? shown.label
        let words = Text(unwidowed: line).foregroundStyle(shown.undelivered != nil || session.state == .known(.error) ? palette.failure : palette.ink)
            .multilineTextAlignment(.leading)
            .lineLimit(question != nil ? nil : typeSize.isAccessibilitySize ? 3 : 2).truncationMode(.head)
            .fixedSize(horizontal: false, vertical: true)
        Group {
            if metrics.compact {
                HStack(spacing: Spacing.item) {
                    VStack(alignment: .leading, spacing: Spacing.hair) {
                        fact(name)
                        words.font(question == nil ? Typography.bodyStrong : Typography.title)
                        if let question { answers(question).padding(.top, Spacing.tight) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if question == nil { BoardRescue(session: session) }
                }
            } else {
                VStack(alignment: .leading, spacing: Spacing.hair) {
                    fact(name)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: Spacing.part) {
                            words.frame(minWidth: Self.narrowest, idealWidth: Self.narrowest, maxWidth: .infinity, alignment: .leading)
                            acts(question).fixedSize()
                        }
                        VStack(alignment: .leading, spacing: Spacing.item) {
                            words
                            acts(question)
                        }
                    }
                    .font(Typography.heading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, metrics.compact ? Spacing.glyph : Spacing.group)
        .modifier(BoardTap { workspace.openSession(session.id, sessionID: session.sessionID, in: $0 ? .aside : .main) })
        .trailed(shown, Trail(session, shown: shown, waits: true))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Dotted(name.title, name.step, shown.label, line).spoken)
        .accessibilityAction(named: Text("打开会话")) { workspace.openSession(session.id, sessionID: session.sessionID) }
    }

    /// 问的那一句与几颗选项并排时至少留它这么宽，再窄就上下排
    private static let narrowest: CGFloat = 220

    private func fact(_ name: TaskName) -> some View {
        // 辅助字号下一行放不下名字与等了多久：各占一行
        let stacks = typeSize.isAccessibilitySize
        return (stacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Spacing.tight))) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
                BoardGlyph(project: project).padding(.leading, -ProjectGlyph.margin / 2)
                if pinned { BoardPin() }
                Text(Dotted(name.title, name.step)).lineLimit(1)
            }
            if !stacks { if metrics.compact { Text(verbatim: "·").readerHidden(true) } else { Spacer(minLength: Spacing.item) } }
            HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
                MacOffMark(session: ask.session)
                LiveText(style: SessionClock.waiting(since: ask.session.stateSince).live(.span)).fixedSize()
            }
        }
        .font(Typography.secondary).foregroundStyle(palette.ink2)
    }

    private func answers(_ question: Question) -> some View {
        BoardAnswers(asking: Asking(session: ask.session, question: question, request: ask.agent.answer, workspace: workspace)).id(question.promptID)
    }

    /// 宽的一行右边能做什么：当场答的几颗选项；能当场救的（管理用量、重试、压缩）；要进去答的、没有别的可做的写去处——那颗只是画出来的，点的是整行。
    @ViewBuilder private func acts(_ question: Question?) -> some View {
        if let question {
            answers(question)
        } else {
            HStack(spacing: Spacing.item) {
                BoardRescue(session: ask.session)
                if ask.session.answerableQuestion != nil || SessionRescue.of(ask.session) == nil {
                    let next = ask.next(in: workspace)
                    HStack(spacing: Spacing.tight) {
                        if let icon = next.icon { Image(icon).readerHidden(true) }
                        Text(next.title)
                    }
                    .modifier(ControlSurface(kind: .secondary, size: .regular)).fixedSize().allowsHitTesting(false).readerHidden(true)
                }
            }
        }
    }
}

extension TaskBoard.Held.Ask {
    /// 点进去做什么：它的 Mac 没开时回答发不出去，先写好；写好了的等它醒来，醒了就去发。
    @MainActor func next(in workspace: Workspace) -> (title: LocalizedStringResource, icon: Icon?, written: Bool) {
        guard let question = session.answerableQuestion else { return ("去看看", nil, false) }
        let written = workspace.services.settings.draftAnswer(for: session.id).answers(question)
        guard MacUnreachable(session, at: workspace.services.speech) != nil else { return (written ? "去发送" : "去回答", nil, false) }
        return (written ? "回答写好了" : "先写好回答", .mac, written)
    }
}

/// 当场答：点一颗就发，停稳了（`Asking.settle`）、不是连点的第二下才认。答到哪了写在选的那颗上（转圈、打勾），没成的写在底下、能再点。
private struct BoardAnswers: View {
    let asking: Asking
    /// 这几颗从什么时候起停在页里这一处。一问一份：别处来了新的一问不冻住这一问
    @State private var still: ContinuousClock.Instant?
    @Environment(\.boardMoves) private var moves
    @Environment(\.palette) private var palette
    @Environment(\.boardMetrics) private var metrics

    var body: some View {
        let state = asking.state
        VStack(alignment: metrics.compact ? .leading : .trailing, spacing: Spacing.tight) {
            // 并排放不下的（辅助字号）一颗一行，不在钮里折行
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Spacing.item) { choices(state) }
                VStack(alignment: .leading, spacing: Spacing.tight) { choices(state) }
            }
            if let failure = state.failure { Text(verbatim: failure).font(Typography.meta).foregroundStyle(palette.failure) }
        }
        .animation(Motion.fade, value: state)
        // 量四条边：只看左上角的话，里面从一排改成一列认不出。量的是在整列里的位置，他自己滚动不算挪；差几点以内的是弹簧的尾巴，也不算
        .onGeometryChange(for: [CGFloat].self) { proxy in
            let frame = proxy.frame(in: .named(BoardMoves.rows))
            return [frame.minX, frame.minY, frame.maxX, frame.maxY].map { ($0 / Self.slack).rounded() }
        } action: { _ in still = .now }
    }

    nonisolated private static let slack: CGFloat = 8

    private func choices(_ state: AskState) -> some View {
        ForEach(Array(asking.question.choices.enumerated()), id: \.offset) { _, value in
            let picked = state.answered && state.picks.contains(value.pick)
            Button { tap(value) } label: {
                Text(value.label).opacity(picked ? 0 : 1).overlay { if picked { mark(state) } }
            }
            .buttonStyle(ControlButtonStyle(kind: picked ? .primary : .secondary))
            .opacity(state.answered && !picked ? ControlMetrics.disabledOpacity : 1)
            .accessibilityLabel(value.label)
        }
    }

    @ViewBuilder private func mark(_ state: AskState) -> some View {
        switch state.trip {
        case .delivered: Image(.checked).font(Glyph.small)
        case .unconfirmed: Image(.unknown).font(Glyph.small)
        default: Spinner(.small, on: palette.onAction)
        }
    }

    private func tap(_ value: AnswerValue) {
        guard !asking.state.answered, !asking.workspace.press.repeated, let still, let moves, max(still, moves.stirred).duration(to: .now) >= Asking.settle else { return }
        asking.tap(value)
    }
}
