import CueStore
import SwiftUI

extension TaskBoard.Item {
    func name(in workspace: Workspace) -> TaskName { task.name(step: leaf, session: agent?.sessionTitle(at: workspace.services.speech), launch: launch) }
}

/// 看板上一件任务的一行：点它进它的会话（还没有会话的打开任务），右键与长按出它的操作，能拖，读屏念它；长什么样由各段自己排（`label`）。
struct BoardTaskRow<Label: View>: View {
    let item: TaskBoard.Item
    let column: TaskBoard.Column
    var pulse = BoardPulse()
    /// 有成果图的：菜单里多一项"看成果"
    var look: (() -> Void)?
    /// `struck`：点了完成、还没落定，名字划掉
    @ViewBuilder let label: (_ name: TaskName, _ struck: Bool) -> Label
    @State private var check = TaskCheck()
    @Environment(Workspace.self) private var workspace

    private var task: Card { item.task }

    var body: some View {
        let name = item.name(in: workspace), next = workspace.next(for: item, shown: workspace.pulse(of: item.agent).shown)
        framed(label(name, check.phase != .idle).frame(maxWidth: .infinity, minHeight: BoardMetrics.row, alignment: .leading), title: name.title)
            .help(tip)
            .taskSpoken(task, title: Dotted(name.title, name.step).spoken, subtasks: item.steps, next: next, aside: aside, check: $check, open: { workspace.openTask(task) },
                        follow: { if let next { workspace.follow(next) } }, activate: { enter(false) }) { menu }
    }

    private var tip: String {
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
        return Dotted(item.project?.shownName, time, item.agent?.state.agentMark).visible
    }

    private var aside: String? {
        let quiet = pulse.shown?.quietSince.map { SessionClock.Quiet(since: $0).format(.now) }
        return Dotted(task.isPinned ? String(localized: "已置顶") : nil, quiet, pulse.handoff?.waiting).nonEmpty?.spoken
    }

    private func enter(_ beside: Bool) { workspace.enter(task, session: item.agent?.state, in: beside ? .aside : .main) }

    @ViewBuilder private var menu: some View {
        if let look { Section { Button(LocalizedStringResource("看成果", table: "Menu"), icon: .looked, action: look) }.menuIcons() }
        CardActions(card: task, opens: item.agent != nil, session: item.agent?.state)
    }

    private func framed(_ row: some View, title: String) -> some View {
        row.modifier(BoardTap(enter: enter)).boardMenu(title: title) { menu }
    }
}

/// 点一行进去：悬停与按下的底是整行。行里可以另有钮（当场答的选项），所以它自己不做成钮——钮里的钮点不到。
struct BoardTap: ViewModifier {
    let enter: (_ beside: Bool) -> Void
    @Environment(Workspace.self) private var workspace

    func body(content: Content) -> some View {
        let row = content.contentShape(.rect).row()
        #if os(macOS)
        row.onTapGesture { enter(NSApp.currentEvent?.modifierFlags.contains(.command) == true) }
        #else
        if workspace.layout == .wide { row.gesture(SessionTap(action: enter)) } else { row.onTapGesture { enter(false) } }
        #endif
    }
}

extension View {
    /// 右键与长按的菜单。行没有自己的底：触屏上长按时系统把它从页上拎起来，换成一张写着名字的纸，不剩几个字浮在影子里。
    func boardMenu(title: String, @ViewBuilder _ menu: @escaping () -> some View) -> some View {
        #if os(macOS)
        contextMenu { menu() }
        #else
        contextMenu { menu() } preview: { BoardFace(title: title).frame(width: 300, height: 56) }
        #endif
    }

    /// 一件任务在看板上的那一份：换段时从原处飞到新处、能拖、点开的任务气泡与完成前的确认指着它。
    /// 挂在这一段每一项的最外层（几条会话各占一行的，连同那几行）：撤掉、冒出来的是整项，转场写在里层轮不到它。
    func boardCard(_ item: TaskBoard.Item, in column: TaskBoard.Column, session: SessionState?) -> some View {
        modifier(BoardCard(item: item, column: column, session: session))
    }
}

private struct BoardCard: ViewModifier {
    let item: TaskBoard.Item
    let column: TaskBoard.Column
    let session: SessionState?
    @Environment(Workspace.self) private var workspace

    func body(content: Content) -> some View {
        let id = item.id
        let card = content
            .completionAsks(claiming: id)
            .taskBubbleAnchor(id, column: column)
            #if os(iOS)
            .taskOrigin(id)
            #endif
            .relaySpot(task: id)
            .boardFlight(item.flight, in: column).benchSpot(item.flight)
        // 做完的不拖
        if column == .done {
            card
        } else {
            card.cardDraggable(.task(id), flight: item.flight, session: session?.sessionID, chip: item.name(in: workspace).title, shape: .rect(cornerRadius: Radius.row))
        }
    }
}

/// 拎在手里、长按浮起来的那一张：行没有自己的底，拿起来才有一张纸。
struct BoardFace: View {
    let title: String
    @Environment(\.palette) private var palette

    var body: some View {
        Text(verbatim: title.textGlyphs).font(Typography.bodyBold).foregroundStyle(palette.ink).lineLimit(1)
            .padding(.horizontal, Spacing.block)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .paper()
    }
}

/// 名字前面的项目图标：看全部项目、又没按项目收拢的那几段才写。
struct BoardGlyph: View {
    let project: UUID
    @Environment(Workspace.self) private var workspace

    var body: some View {
        if workspace.scopedProject == nil, let project = workspace.catalog?.project(project) {
            ProjectGlyph(project: project).help(project.shownName).accessibilityLabel(project.shownName)
        }
    }
}

struct BoardPin: View {
    @Environment(\.palette) private var palette

    var body: some View {
        Image(.pin).font(.system(size: TaskMetrics.pin)).foregroundStyle(palette.ink3).readerHidden(true)
    }
}

struct BoardShot: View {
    let shot: CueShown
    let group: String
    let open: (PreviewOpening) -> Void

    var body: some View {
        DeliverableTile(
            preview: shot.preview, label: shot.look, shape: .strip(height: Self.height), captioned: false, zoom: PreviewZoomKey(group: group, preview: shot.id)
        ) { _ in open(Self.opening(shot, group: group)) }
    }

    static func opening(_ shot: CueShown, group: String) -> PreviewOpening {
        PreviewOpening(preview: shot.preview, batch: [shot.preview], group: group, looks: [shot.id: shot.look])
    }

    #if os(macOS)
    private static let height: CGFloat = 26
    #else
    private static let height: CGFloat = 32
    #endif
}
