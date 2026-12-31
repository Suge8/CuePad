import CueStore
import SwiftUI

/// 看板上的一件任务：同样的点按、菜单与读屏，长什么样看它在哪（`Look`）。
struct BoardTaskCard: View {
    enum Look {
        /// 进行中那一列的卡
        case card
        /// 总览里在跑的一行（`BoardLine`）：没有纸
        case line
        /// 待办的一行，没有卡。`leads`：这个项目的头一件，上面写项目；`next`：整列的头一件，单独一页时放大
        case row(leads: Bool, next: Bool)
        /// 做完的一格、放大的一件（`DoneFace`）
        /// `alone`：一行只有它一张
        case tile(alone: Bool)
        case spread
    }

    let item: TaskBoard.Item
    var look = Look.card
    @Binding var opened: PreviewOpening?
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    #if os(iOS)
    @Environment(\.zoomNamespace) private var zoom
    #endif

    private var task: Card { item.task }
    private var project: Project? { workspace.named(item.project) }
    private var name: TaskName { task.name(step: item.leaf, session: item.agent?.sessionTitle(at: workspace.services.speech), launch: item.launch) }
    private var column: TaskBoard.Column {
        switch look {
        case .card, .line: .advancing
        case .row: .todo
        case .tile, .spread: .done
        }
    }

    var body: some View {
        let now = workspace.shownPulse(of: item)
        let next = workspace.next(for: item, shown: now.shown)
        let pulse = column == .advancing ? now : BoardPulse()
        framed {
            switch look {
            case .card: card(pulse)
            case .line: BoardLine(title: name.title, pinned: task.isPinned, project: project, pulse: pulse, said: note)
            case .row(let leads, let first): row(next, leads: leads, first: first)
            case .tile(let alone): finished(spread: false, alone: alone)
            case .spread: finished(spread: true, alone: false)
            }
        }
        .help(tip)
        .taskSpoken(task, title: Dotted(name.title, name.step).spoken, subtasks: item.steps, next: next, aside: aside(pulse), open: tap, follow: { follow(next) }, ringed: false) { menu }
        .completionAsks(claiming: task.id)
    }

    /// 看的是做到哪了：那一句（`BoardNow`）最大最深，名字只用来认是哪件，小一档、浅一档、只占一行，有那一句时步骤名也不写（悬停看全）；名字前面是填着状态的 Agent 图标（`AgentGrain`）。
    private func card(_ pulse: BoardPulse) -> some View {
        VStack(alignment: .leading, spacing: BoardCardMetrics.footGap) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                if let shown = pulse.shown { AgentGrain(agent: pulse.agent, shown: shown) }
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
            BoardNow(pulse: pulse, said: note, lines: 3, leads: true)
            BoardFoot {
                if let project { BoardProjectTag(project: project) } else { Color.clear.frame(width: 0) }
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    BoardVitals(pulse: pulse, project: project)
                    if let session = pulse.session { BoardRescue(session: session, rescue: pulse.rescue) }
                }
                .font(TaskMetrics.caption).lineLimit(1)
            }
            .boardFootHeight(BoardCardMetrics.vitals)
        }
        .padding(.vertical, BoardCardMetrics.pad)
        .boardCard(running: pulse.isRunning)
    }

    private func row(_ next: TaskNext?, leads: Bool, first: Bool) -> some View {
        VStack(alignment: .leading, spacing: first ? Spacing.tight : Spacing.hair) {
            if leads, let project { BoardProjectTag(project: project, marked: true) }
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: Spacing.hair) {
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
                        if task.isPinned { BoardPin() }
                        BoardCardTitle(name.title, lines: first ? 3 : nil).emphasis(.regular).foregroundStyle(palette.ink)
                    }
                    .font(first ? Typography.wait : TaskMetrics.lineFont)
                    if let about = Dotted(item.steps.map { "\($0.done)/\($0.total)" }, name.step ?? note).nonEmpty {
                        Text(about).font(TaskMetrics.caption).foregroundStyle(palette.ink3).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                #if os(iOS)
                if let next, next.starts { TaskNextMark(next: next, primary: first, large: true).padding(.leading, first ? Spacing.item : 0) } else { agent }
                #else
                agent
                #endif
            }
        }
        .padding(.vertical, Self.rowGap)
        .contentShape(.rect)
        #if os(iOS)
        .zoomSource(task.id, in: zoom, on: palette.desk)
        #endif
    }

    #if os(iOS)
    /// 行尾那颗钮自己有 44 点高，行与行不再多空
    private static let rowGap = Spacing.hair
    #else
    private static let rowGap = Spacing.glyph
    #endif

    @ViewBuilder private var agent: some View {
        if let session = item.agent?.state { AgentMark(session: session, font: TaskMetrics.caption, named: false).padding(.leading, Spacing.item) }
    }

    private func finished(spread: Bool, alone: Bool) -> some View {
        DoneFace(item: item, title: name.title, project: project, spread: spread, alone: alone)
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

    private func tap() {
        #if os(macOS)
        enter(NSApp.currentEvent?.modifierFlags.contains(.command) == true)
        #else
        enter(false)
        #endif
    }

    private func enter(_ beside: Bool) { workspace.enter(task: task.id, in: beside ? .aside : .main, grows: column == .todo) }

    private func follow(_ next: TaskNext?) {
        if let next { workspace.follow(next) }
    }

    @ViewBuilder private var menu: some View {
        if let shot { Section { Button(LocalizedStringResource("查看图片", table: "Menu"), icon: .photo) { opened = BoardShot.opening(shot, group: item.id.uuidString) } } }
        CardActions(card: task, session: item.agent?.state)
    }

    /// 做完的那几件，墙上的那张图
    private var shot: CueShown? { column == .done ? item.shot : nil }

    #if os(macOS)
    private func framed(@ViewBuilder _ card: () -> some View) -> some View {
        card()
            .modifier(PressFeedback(pressed: false, kind: .card))
            .onTapGesture { tap() }
            .contextMenu { menu }
    }
    #else
    private func framed(@ViewBuilder _ card: () -> some View) -> some View {
        Group {
            if workspace.layout == .wide { card().gesture(SessionTap(action: enter)) }
            else { card().onTapGesture { tap() } }
        }
            .contentShape(.contextMenuPreview, .rect(cornerRadius: Radius.card))
            .modifier(HeldMenu(items: menu, shot: shot))
    }
    #endif
}

#if os(iOS)
/// 长按出菜单；带图的，那张图同时照它自己的比例放大了看。
private struct HeldMenu<Items: View>: ViewModifier {
    let items: Items
    let shot: CueShown?

    func body(content: Content) -> some View {
        if let shot {
            content.contextMenu { items } lifting: {
                DeliverableTile(preview: shot.preview, label: shot.look, shape: .work(tallest: Self.tallest), captioned: false, zoom: PreviewZoomKey(group: "held", preview: shot.id)) { _ in }
                    .frame(width: Self.width)
            }
        } else {
            content.contextMenu { items }
        }
    }

    private static var width: CGFloat { 360 }
    private static var tallest: CGFloat { 560 }
}
#endif
