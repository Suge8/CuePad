import CueStore
import SwiftUI

/// 看板上的一件任务：同样的点按、菜单与读屏，长什么样看它在哪（`Look`）。
struct BoardTaskCard: View {
    enum Look {
        /// 进行中那一列的卡
        case card
        /// 总览里在跑的一行（`BoardLine`）：没有纸
        case line
        /// 待办的一行，没有卡。`leads`：这个项目的头一件，写上项目；`beside`：项目单独占左边一列（单独一页时），不然写在标题上面
        case row(leads: Bool, beside: Bool)
        /// 做完的一格、放大的一件（`DoneFace`）
        /// `alone`：一行只有它一张
        case tile(alone: Bool)
        case spread
    }

    let item: TaskBoard.Item
    var look = Look.card
    var project: Project?
    @Binding var opened: PreviewOpening?
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    private var task: Card { item.task }
    private var name: TaskName { task.name(step: item.leaf, session: item.agent?.sessionTitle(at: workspace.services.speech), launch: item.launch) }
    private var column: TaskBoard.Column {
        switch look {
        case .card, .line: .advancing
        case .row: .todo
        case .tile, .spread: .done
        }
    }

    var body: some View {
        let now = workspace.shownPulse(of: item.agent)
        let next = workspace.next(for: item, shown: now.shown)
        let pulse = column == .advancing ? now : BoardPulse()
        framed {
            switch look {
            case .card: card(pulse)
            case .line: BoardLine(title: name.title, pinned: task.isPinned, pulse: pulse, said: note)
            case .row(let leads, let beside): row(next, leads: leads, beside: beside)
            case .tile(let alone): finished(spread: false, alone: alone)
            case .spread: finished(spread: true, alone: false)
            }
        }
        .help(tip)
        .taskSpoken(task, title: Dotted(name.title, name.step).spoken, subtasks: item.steps, next: next, aside: aside(pulse), open: open, follow: { follow(next) }, activate: tap) { menu }
        .completionAsks(claiming: task.id)
        .taskBubbleAnchor(task.id, column: column)
    }

    /// 看的是做到哪了：那一句（`BoardNow`）最大最深，名字只用来认是哪件，小一档、浅一档、只占一行，有那一句时步骤名也不写（悬停看全）；名字前面是填着状态的 Agent 图标（`AgentGrain`）。
    private func card(_ pulse: BoardPulse) -> some View {
        VStack(alignment: .leading, spacing: BoardCardMetrics.footGap) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                if let shown = pulse.shown, let session = pulse.session { AgentGrain(agent: session.agent, shown: shown) }
                VStack(alignment: .leading, spacing: Spacing.hair) {
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
                        if task.isPinned { BoardPin() }
                        BoardCardTitle(name.title, lines: 1).emphasis(.regular).foregroundStyle(palette.ink2)
                    }
                    .font(Typography.doingName)
                    if note == nil, let step = name.step { BoardStep(step, ink: palette.ink2) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if pulse.speaks || pulse.shown?.isOffline == false || note != nil { BoardNow(pulse: pulse, said: note, lines: 3, leads: true) }
            BoardFoot(glyph: BoardCardMetrics.footGlyph) {
                if let project { BoardProjectTag(project: project, under: pulse.shown == nil ? nil : AgentGrain.side) } else { Color.clear.frame(width: 0) }
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    BoardVitals(pulse: pulse)
                    if let session = pulse.session { BoardRescue(session: session) }
                }
                .font(TaskMetrics.caption).lineLimit(1)
            }
            .boardFootHeight(BoardCardMetrics.vitals)
        }
        .padding(.vertical, BoardCardMetrics.pad)
        .boardCard(running: pulse.isRunning)
    }

    private func row(_ next: TaskNext?, leads: Bool, beside: Bool) -> some View {
        HStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                if beside, let project { BoardProjectTag(project: project).frame(width: TodoRowMetrics.lead, alignment: .leading).opacity(leads ? 1 : 0) }
                VStack(alignment: .leading, spacing: Spacing.hair) {
                    if !beside, leads, let project { BoardProjectTag(project: project).padding(.bottom, Spacing.hair) }
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
                        if task.isPinned { BoardPin() }
                        BoardCardTitle(name.title).emphasis(.regular).foregroundStyle(palette.ink)
                    }
                    .font(TaskMetrics.lineFont)
                    if let about = Dotted(item.steps.map { "\($0.done)/\($0.total)" }, name.step ?? note).nonEmpty {
                        Text(about).font(TaskMetrics.caption).foregroundStyle(palette.ink3).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            #if os(iOS)
            if let next, next.starts { TaskNextMark(next: next, large: true) } else { agent }
            #else
            agent
            #endif
        }
        .padding(.vertical, Spacing.glyph)
        .frame(minHeight: beside ? TodoRowMetrics.height : nil)
        .contentShape(.rect)
    }

    @ViewBuilder private var agent: some View {
        if let session = item.agent?.state { AgentMark(session: session, font: TaskMetrics.caption, named: false).padding(.leading, Spacing.item) }
    }

    private func finished(spread: Bool, alone: Bool) -> some View {
        DoneFace(item: item, title: name.title, project: project, spread: spread, alone: alone) { opened = $0 }
    }

    private var note: String? {
        let said = item.agent.flatMap { SessionProgress.said(of: $0.state) }.flatMap { SessionProgress.line($0, after: name.title) } ?? SessionProgress.firstLine(task.rest)
        return said == name.step ? nil : said
    }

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
        return Dotted(column == .advancing ? name.title : nil, column == .advancing ? name.step : nil, item.project?.shownName, time, agent).visible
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

private enum TodoRowMetrics {
    /// 单独一页时左边写项目的那一列
    static let lead: CGFloat = 94
    static let height: CGFloat = 58
}
