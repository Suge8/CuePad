import CueEditor
import CueStore
import CueText
import SwiftUI

/// 写好没发出去的那句：就是输入框，字直接改；底下一排是交给谁，右下那架飞机发出去。
/// 发出去了，字离了手成一颗水滴（`DropTray`），框收成对话页的输入框那么高：有了对话，那一个就在原处接上。
struct TaskLetter: View {
    let draft: TaskDraft
    @State private var more = false
    @State private var sent = 0
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.sendPath) private var path
    @Environment(\.replyRoom) private var room

    var body: some View {
        if let facts = draft.facts, let editing = draft.editing { letter(facts, editing) } else { Color.clear.frame(height: Self.shut) }
    }

    private func letter(_ facts: TaskFacts, _ editing: CardEditing) -> some View {
        let away = draft.away(in: workspace), status = away ? nil : status(facts)
        return VStack(alignment: .leading, spacing: 0) {
            ScrollCap {
                ScrollView {
                    VStack(alignment: .leading, spacing: Spacing.group) {
                        TaskText(card: facts.card, editing: editing, submit: send)
                        StepRows(steps: facts.steps)
                        ForEach(facts.schedules) { ScheduleStrip(scheduled: $0) }
                    }
                    .padding(.horizontal, ComposerMetrics.textLead).padding(.top, Spacing.panel).padding(.bottom, Spacing.item)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onScrollGeometryChange(for: Bool.self) { $0.contentSize.height - $0.contentOffset.y > $0.containerSize.height + 2 } action: { more = $1 }
                .fadesEdge(.bottom, when: more)
            }
            // 离了手的那几个字当场归水滴画（`DropTray`），这里不留影子
            .animation(away ? nil : Motion.fade) { $0.opacity(away ? 0 : 1) }
            .background(alignment: .topLeading) {
                Color.clear.frame(width: 0, height: 0).departsHere(scale: Typography.taskTitleScale).padding(.leading, ComposerMetrics.textLead).padding(.top, Spacing.panel)
            }
            if facts.card.archivedAt == nil { tools(facts, editing, away: away) } else { ArchivedRow(task: facts.card.id) }
        }
        .frame(maxHeight: away ? Self.shut : room - Spacing.group, alignment: .bottom)
        .fixedSize(horizontal: false, vertical: !away)
        .clipShape(.rect(cornerRadius: Radius.field))
        .replyGlass()
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { if !draft.away(in: workspace) { draft.brim = $0 } }
        .animation(Motion.reduced ? nil : Motion.Send.lift, value: away)
        .allowsHitTesting(!away)
        .composerNotice(status != nil) { if let status { LaunchStatusLine(status: status) } }
        .animation(Motion.fade, value: status == nil)
        .sensoryFeedback(.success, trigger: sent)
        .task { await DebugHooks.pressSendIfAsked(session: true, send) }
    }

    private func tools(_ facts: TaskFacts, _ editing: CardEditing, away: Bool) -> some View {
        let sendable = draft.sendable(in: workspace)
        return HStack(spacing: 0) {
            CardInsertMenu(editing: editing) { PlusGlyph() }.frame(width: ComposerMetrics.slot, height: ComposerMetrics.slot)
            HandOffControls(draft: draft, facts: facts)
                .environment(\.bareChips, true).environment(\.chipHeight, ComposerMetrics.glyph).environment(\.bubbleInset, ComposerMetrics.glyphEdge)
                .padding(.leading, -ComposerMetrics.toolsPull)
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(away ? Motion.yield : Motion.fade) { $0.opacity(away && !Self.keepsTools ? 0 : 1) }
            Button(action: send) { SendGlyph(away ? .busy : sendable ? .ready : .idle) }
                .buttonStyle(PressStyle(.button)).disabled(!sendable).accessibilityLabel("开始")
                .frame(width: ComposerMetrics.slot, height: ComposerMetrics.slot)
        }
    }

    private func status(_ facts: TaskFacts) -> LaunchStatus? {
        LaunchStatus(draft.launching(in: workspace), noMac: facts.options.host == nil && draft.session == nil, agents: draft.session == nil ? draft.agents : nil, at: services.speech)
    }

    private func send() {
        guard let id = draft.send(in: workspace) else { return }
        path?.depart(id)
        sent += 1
        services.settings.play(.send)
        #if os(iOS)
        UIApplication.shared.dropKeyboard()
        #endif
    }

    /// 对话页的输入框空着时多高（`ReplyBar`）；Mac 上那一个一直带着底下那一排
    #if os(macOS)
    static let shut = ComposerMetrics.openOneLine
    private static let keepsTools = true
    #else
    static let shut = ComposerMetrics.slot
    private static let keepsTools = false
    #endif
}

/// 任务的正文，边写边存：头一段是它的名字，字大一档。
private struct TaskText: View {
    let card: Card
    let editing: CardEditing
    let submit: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        let theme = CueEditorTheme.task(palette), names = CueVariables.names(in: editing.text)
        VStack(alignment: .leading, spacing: Spacing.item) {
            field(theme).overlay(alignment: .bottomLeading) { hint }
            if !names.isEmpty { VariablesFields(card: card, names: names) }
        }
    }

    @ViewBuilder private func field(_ theme: CueEditorTheme) -> some View {
        #if os(macOS)
        editing.fittedField(card, theme: theme, submit: submit)
        #else
        CardTextField(card: card, editing: editing, theme: theme, fits: true)
        #endif
    }

    @ViewBuilder private var hint: some View {
        let text = editing.text
        if let newline = text.firstIndex(of: "\n"), text.index(after: newline) == text.endIndex {
            Text("补充细节").font(Typography.reading).foregroundStyle(palette.ink3).lineLimit(1).allowsHitTesting(false).readerHidden(true)
        }
    }
}

/// 分了几步的，各步：点了去那一步。
private struct StepRows: View {
    let steps: [Card]
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        if !steps.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.item) {
                ForEach(steps) { step in
                    Button { workspace.enter(task: step.id) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                            TaskRingView(status: step.status, size: 16)
                            Text(verbatim: step.heading).font(Typography.reading).foregroundStyle(step.status == .done ? palette.ink3 : palette.ink).multilineTextAlignment(.leading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                    }
                    .buttonStyle(PressStyle(.wide))
                    .accessibilityValue(TaskSpeech.value(step.status))
                }
            }
        }
    }
}

/// 从归档里点开的：先取回来，才谈得上接着做。
private struct ArchivedRow: View {
    let task: UUID
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: Spacing.item) {
            Label("已归档", icon: .archive).font(Typography.secondary).foregroundStyle(palette.ink2)
            Spacer(minLength: 0)
            Button("恢复") { [task] in workspace.perform { try await $0.unarchive(task) } }.buttonStyle(ControlButtonStyle(kind: .secondary, size: .compact))
        }
        .padding(.leading, ComposerMetrics.textLead).padding(.trailing, Spacing.group)
        .frame(height: ComposerMetrics.slot)
    }
}

/// 没经过对话就做完了的：写的那句，和做完的那一行、结论上挂着的图。
struct ClosedTask: View {
    let card: Card
    let finish: FinishedTask
    let shots: [CueShown]
    @State private var opened: PreviewOpening?
    @State private var folds = ChatFolds()
    @Environment(\.chatBottomInset) private var bottom

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Conversation.spacing) {
                SpeechBubble(id: card.id, text: card.body, underway: nil, look: .session, acts: .menu, actions: MessageActions(text: card.body, kind: .cue))
                FinishLine(task: finish)
                if !shots.isEmpty { CueShots(shots: shots, group: card.id.uuidString) { opened = $0 }.padding(.leading, FinishLine.lead) }
            }
            .padding(.horizontal, Spacing.page).padding(.vertical, ChatLayout.edge)
            .frame(maxWidth: Spacing.reading + 2 * Spacing.page).frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaPadding(.bottom, bottom)
        .environment(\.chatFolds, folds)
        .previewPresenter($opened, reply: .cue)
    }
}

/// 做完了的接着说：说的写进那件任务，它回到待办，再同没开始的一样交出去。
struct ClosedReply: View {
    @Bindable var draft: TaskDraft
    @FocusState private var focused: Bool
    @State private var sent = 0
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.sendPath) private var path

    var body: some View {
        if let facts = draft.facts {
            let sendable = draft.sendable(in: workspace), away = draft.away(in: workspace)
            let status = away ? nil : LaunchStatus(draft.launching(in: workspace), noMac: facts.options.host == nil && draft.session == nil, agents: draft.agents, at: services.speech)
            Composer(
                draft: $draft.reply, prompt: "接着说", label: "接着说", focus: $focused, cardsFrom: facts.card.projectID, form: Self.form,
                showsSendEmpty: away, tooled: draft.agents != nil, submit: send,
                header: { EmptyView() }, tools: { HandOffControls(draft: draft, facts: facts) },
                send: {
                    Button(action: send) { SendGlyph(away ? .busy : sendable ? .ready : .idle) }.buttonStyle(PressStyle(.button)).disabled(!sendable).accessibilityLabel("发送")
                })
            .composerNotice(status != nil) { if let status { LaunchStatusLine(status: status) } }
            .allowsHitTesting(!away)
            .sensoryFeedback(.success, trigger: sent)
        }
    }

    private func send() {
        guard let id = draft.send(in: workspace) else { return }
        path?.depart(id)
        sent += 1
        services.settings.play(.send)
        #if os(iOS)
        $focused.drop()
        #endif
    }

    #if os(macOS)
    private static let form = ComposerForm.open
    #else
    private static let form = ComposerForm.line(opensOnFocus: true)
    #endif
}

/// 还没有对话时页头第二行写什么：没开始、正在开，或做完了。
struct TaskStage: View {
    let draft: TaskDraft
    var font = Typography.toolbarSubtitle
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        Group {
            if draft.away(in: workspace) {
                let agent = draft.session == nil ? draft.facts?.opening?.launch?.agent ?? draft.choice(in: workspace)?.agent : nil
                Text(agent.map { "正在新建 \($0.name) 会话…" } ?? "正在发送…").foregroundStyle(palette.ink2)
            } else if draft.closed, let task = draft.facts?.card.id {
                DoneNote(work: task)
            } else {
                Text("未开始").foregroundStyle(palette.ink3)
            }
        }
        .font(font).lineLimit(1)
    }
}

/// 还没有对话时标题的菜单：移到别的项目，与这件任务自己的操作。
struct TaskDraftMenu: View {
    let card: Card

    var body: some View {
        Section {
            Menu(LocalizedStringResource("移到项目", table: "Menu"), icon: CardMenu.Item.move.icon) { MoveProjects(cards: [card.id], from: card.projectID) }
        }
        CardActions(card: card)
    }
}

extension CueEditorTheme {
    static func task(_ palette: Palette) -> CueEditorTheme {
        var theme = editor(palette, horizontalInset: 0, verticalInset: 0)
        theme.textColor = CueColor(palette.ink2)
        theme.title = Title(font: Typography.taskTitleFont, color: CueColor(palette.ink), spacing: Spacing.item)
        return theme
    }
}
