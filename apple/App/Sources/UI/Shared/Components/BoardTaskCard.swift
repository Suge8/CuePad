import CueStore
import SwiftUI

struct BoardTaskCard: View {
    let item: TaskBoard.Item
    let column: TaskBoard.Column
    var project: Project?
    /// 总览里在跑的一行（`BoardLine`）：同一件事、同样的点按与菜单，只是没有纸、排成一行。
    var line = false
    @Binding var opened: PreviewOpening?
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Namespace private var card

    private var task: Card { item.task }
    private var name: TaskName { task.name(step: item.leaf, session: item.agent?.sessionTitle(at: workspace.services.speech), launch: item.launch) }
    private var advancing: Bool { column == .advancing }

    var body: some View {
        let now = workspace.shownPulse(of: item.agent)
        let next = workspace.next(for: item, shown: now.shown)
        let pulse = advancing ? now : BoardPulse()
        framed {
            if line {
                BoardLine(title: name.title, pinned: task.isPinned, pulse: pulse, said: note)
            } else {
                card(pulse, next: next)
            }
        }
        .help(tip)
        .taskSpoken(task, title: Dotted(name.title, name.step).spoken, subtasks: item.steps, next: next, aside: aside(pulse), open: open, follow: { follow(next) }, activate: tap) { menu }
        .completionAsks(claiming: task.id)
        .taskBubbleAnchor(task.id, column: column)
    }

    private func card(_ pulse: BoardPulse, next: TaskNext?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if column == .done, let shot = item.shot { shown(shot, hero: true).padding(.top, TaskMetrics.cardPadding) }
            VStack(alignment: .leading, spacing: BoardCardMetrics.footGap) {
                head(pulse, ink: titleInk(resting: pulse.tier == .resting && advancing))
                if advancing, pulse.speaks || pulse.shown?.isOffline == false || note != nil { BoardNow(pulse: pulse, said: note) }
                BoardFoot(glyph: BoardCardMetrics.footGlyph) {
                    if let project { BoardProjectTag(project: project) } else { Color.clear.frame(width: 0) }
                    facts(pulse, next: next)
                }
                .boardFootHeight(advancing ? BoardCardMetrics.vitals : BoardCardMetrics.foot)
            }
            .padding(.vertical, advancing ? BoardCardMetrics.pad : BoardCardMetrics.compactPad)
        }
        .environment(\.gaugeCard, card)
        .boardCard(running: pulse.isRunning)
        .boardRescue(pulse.session)
    }

    /// 在跑的标题大一档，前面是填着状态的 Agent 图标（`AgentGrain`），说到哪了在它底下单独一块（`BoardNow`）；待办、做完的收紧，那一句跟着标题，图标在行尾。
    private func head(_ pulse: BoardPulse, ink: Color) -> some View {
        HStack(alignment: advancing ? .firstTextBaseline : .top, spacing: Spacing.item) {
            if let shown = pulse.shown, let session = pulse.session { AgentGrain(agent: session.agent, shown: shown) }
            VStack(alignment: .leading, spacing: Spacing.hair) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
                    if task.isPinned { BoardPin() }
                    title(ink: ink)
                }
                .font(advancing ? Typography.bodyStrong : TaskMetrics.lineFont)
                if let step = name.step { BoardStep(step, ink: ink) }
                if !advancing, let note {
                    Text(verbatim: note).font(TaskMetrics.caption).foregroundStyle(palette.ink3).lineLimit(1).readerHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !advancing, let session = item.agent?.state { AgentMark(session: session, font: TaskMetrics.caption, named: false) }
            if column != .done, let shot = item.shot { shown(shot) }
        }
    }

    private func facts(_ pulse: BoardPulse, next: TaskNext?) -> some View {
        HStack(spacing: Spacing.item) {
            Spacer(minLength: 0)
            if advancing {
                BoardVitals(pulse: pulse)
                if let session = pulse.session, SessionRescue.of(session) != nil { BoardRescue(session: session, reserves: true).hidden().frame(height: 0) }
            } else {
                HStack(spacing: Spacing.glyph) {
                    if let steps = item.steps { Text(verbatim: "\(steps.done)/\(steps.total)").foregroundStyle(palette.ink3) }
                    if let finished { Text(verbatim: finished).foregroundStyle(palette.ink3) }
                    #if os(iOS)
                    if column == .todo, let next, next.starts { TaskNextMark(next: next) }
                    #endif
                }
                .fixedSize()
            }
        }
        .font(TaskMetrics.caption).lineLimit(1)
    }

    private func shown(_ shot: CueShown, hero: Bool = false) -> some View {
        BoardShot(shot: shot, group: task.id.uuidString, hero: hero) { opened = $0 }
    }

    private func titleInk(resting: Bool) -> Color {
        resting ? palette.ink2 : column.titleInk(palette)
    }

    private func title(ink: Color) -> some View {
        BoardCardTitle(name.title).emphasis(.regular)
            .foregroundStyle(ink)
    }

    private var note: String? {
        let said = item.agent.flatMap { SessionProgress.said(of: $0.state) }.flatMap { SessionProgress.line($0, after: name.title) } ?? SessionProgress.firstLine(task.rest)
        return said == name.step ? nil : said
    }

    private var finished: String? { column == .done ? task.completedAt.map { DateLabel.short($0) } : nil }

    private var tip: String {
        let agent = item.agent?.state.agentMark
        let time: String? = switch column {
        case .advancing:
            switch TaskPace.of(task, steps: item.steps) {
            case .left(let seconds): TaskPace.left(seconds)
            case .ran(let since): SessionClock.duration(Date.now.timeIntervalSince(since))
            case nil: nil
            }
        case .done: task.completedAt?.formatted(date: .omitted, time: .shortened)
        case .todo: DateLabel.short(task.todoAt ?? task.createdAt)
        case .waiting: nil
        }
        return Dotted(item.project?.shownName, time, agent).visible
    }

    private func aside(_ pulse: BoardPulse) -> String? {
        Dotted(task.isPinned ? String(localized: "已置顶") : nil, pulse.handoff?.waiting).nonEmpty?.spoken
    }

    private func open() { workspace.openTask(task) }

    private func tap() {
        #if os(macOS)
        enter(NSApp.currentEvent?.modifierFlags.contains(.command) == true)
        #else
        enter(false)
        #endif
    }

    private func enter(_ beside: Bool) { workspace.enter(task, session: item.agent?.state, in: beside ? .aside : .main) }

    private func follow(_ next: TaskNext?) {
        if let next { workspace.follow(next) }
    }

    @ViewBuilder private var menu: some View {
        let session = item.agent?.state
        if let shot = item.shot {
            Section { Button(LocalizedStringResource("看成果", table: "Menu"), icon: .looked) { opened = BoardShot.opening(shot, group: task.id.uuidString) } }.menuIcons()
        }
        CardActions(card: task, opens: session != nil, session: session)
    }

    #if os(macOS)
    private func framed(@ViewBuilder _ card: () -> some View) -> some View {
        card()
            .modifier(PressFeedback(pressed: false, kind: .card))
            .onTapGesture { tap() }
            .contextMenu { menu }
    }
    #else
    /// 按住 0.2 秒卡就拎起来、能拖（`BoardLift`）；接着按住不动到半秒出长按菜单，菜单出来后往菜单外一挪是系统的拖放（`BoardColumn` 挂的 `draggable`，
    /// 系统把两者放在同一次长按里），往菜单里挪是在菜单里选。
    private func framed(@ViewBuilder _ card: () -> some View) -> some View {
        Group {
            if workspace.layout == .wide { card().gesture(SessionTap(action: enter)) }
            else { card().onTapGesture { tap() } }
        }
            .contentShape(.contextMenuPreview, .rect(cornerRadius: Radius.card))
            .taskOrigin(task.id)
            .contextMenu { menu }
    }
    #endif
}
