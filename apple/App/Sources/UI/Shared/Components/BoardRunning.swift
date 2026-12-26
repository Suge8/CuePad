import CueStore
import SwiftUI

/// 在跑的：按项目收拢，一件一行。没了动静的、出了岔子的连同它那个项目排前面；几步同时在跑的，每一步一行、各进各的。
struct BoardRunning: View {
    let board: TaskBoard
    @BoardLifted private var lifted
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let groups = workspace.grouped(board.advancing)
        // 空着时只是没有内容，这一段还在：第一件进来是在里面添一行，飞得过来
        VStack(alignment: .leading, spacing: 0) {
            if !groups.isEmpty || lifted {
                BoardSectionTitle(column: .advancing)
                ForEach(groups) { group in
                    if workspace.scopedProject == nil { BoardProjectTitle(project: group.id, first: group.id == groups.first?.id) }
                    ForEach(group.work) { BoardWork(work: $0) }
                }
                if groups.isEmpty { BoardEmpty("拖一件待办到这里开始") }
            }
        }
        .boardArea(.advancing, on: board)
    }
}

private struct BoardProjectTitle: View {
    let project: UUID
    let first: Bool
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        if let project = workspace.catalog?.project(project) {
            HStack(spacing: Spacing.hair) {
                ProjectGlyph(project: project).padding(.leading, -ProjectGlyph.margin / 2)
                Text(project.shownName).font(Typography.secondary).foregroundStyle(palette.ink2).lineLimit(1)
            }
            // 行高是点按的高，字上面空着一截：项目名往下收，挨着自己那一组
            .padding(.top, first ? Spacing.glyph : Spacing.part).padding(.bottom, -Spacing.glyph)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
    }
}

struct BoardWork: View {
    let work: TaskBoard.Work
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let single = work.agents.count < 2, pulse = workspace.pulse(of: work.agent)
        VStack(alignment: .leading, spacing: 0) {
            BoardTaskRow(item: work.item, column: .advancing, pulse: pulse) { name, struck in
                BoardLine(title: name.title, pinned: work.item.task.isPinned, struck: struck, steps: work.item.steps, pulse: single ? pulse : nil)
            }
            if !single { ForEach(work.agents, id: \.state.sessionID) { BoardStepLine(agent: $0) } }
        }
        .boardCard(work.item, in: .advancing, session: work.agent?.state)
    }
}

/// 一件任务里一条会话的一行：几步同时在跑时各占一行，等你的那件里还在跑的也是它。
struct BoardStepLine: View {
    let agent: SessionListItem
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let name = agent.name(at: workspace.services.speech), pulse = workspace.pulse(of: agent)
        BoardLink(to: agent.state) { BoardLine(title: name.step ?? name.title, part: true, pulse: pulse).frame(minHeight: BoardMetrics.row) }
            .boardMenu(title: name.step ?? name.title) { SessionActions(session: agent.state, task: agent.task) }
            .accessibilityLabel(Dotted(name.step ?? name.title, pulse.shown?.label).spoken)
    }
}

/// 点一行进一条会话。
struct BoardLink<Label: View>: View {
    let to: SessionState
    @ViewBuilder let label: Label
    @Environment(Workspace.self) private var workspace

    var body: some View {
        Button { workspace.openSession(to.id, sessionID: to.sessionID, in: column) } label: { label.contentShape(.rect) }
            .buttonStyle(RowStyle())
            .accessibilityHint(Text("打开会话"))
    }

    private var column: Workspace.Column {
        #if os(macOS)
        NSApp.currentEvent?.modifierFlags.contains(.command) == true ? .aside : .main
        #else
        .main
        #endif
    }
}

/// 一行字：名字、此刻在做什么，行尾是做到第几步、上下文、多久了；左边挂着它的航迹。窄的只写名字与多久，没了动静、出了岔子的行尾换成那几个字。
struct BoardLine: View {
    let title: String
    var pinned = false
    var struck = false
    /// 任务里的一步：比任务名轻一档、往里缩一格
    var part = false
    var steps: TaskProgress?
    /// 这一行就是它的会话；几条会话各占一行时任务那一行没有
    let pulse: BoardPulse?
    @Environment(\.palette) private var palette
    @Environment(\.boardMetrics) private var metrics
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Spacing.hair) {
                    name.lineLimit(2)
                    if let pulse { HStack(alignment: .firstTextBaseline, spacing: Spacing.item) { BoardDoing(pulse: pulse, brief: true); clock(pulse) } }
                }
                .padding(.vertical, Spacing.tight)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.group) {
                    name.layoutPriority(1)
                    if let pulse, !metrics.compact { BoardDoing(pulse: pulse) }
                    Spacer(minLength: 0)
                    if let steps { Text(verbatim: "\(steps.done)/\(steps.total)").foregroundStyle(palette.ink3).fixedSize() }
                    if let pulse {
                        if metrics.compact, pulse.stands { BoardDoing(pulse: pulse, brief: true).fixedSize() } else { clock(pulse) }
                        if let session = pulse.session { BoardRescue(session: session, reserves: true) }
                    }
                }
            }
        }
        .font(Typography.secondary)
        .lineLimit(1)
        .padding(.leading, part ? Spacing.block : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(Trails(pulse: pulse))
    }

    private var name: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
            if pinned { BoardPin() }
            Text(verbatim: title.textGlyphs).font(part ? Typography.body : Typography.bodyStrong)
                .strikethrough(struck, color: palette.ink3)
                .foregroundStyle(struck ? palette.ink3 : pulse?.tier == .resting ? palette.ink2 : palette.ink)
        }
    }

    private func clock(_ pulse: BoardPulse) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.group) {
            if !metrics.compact, let meter = pulse.meter { ContextFact(meter: meter) }
            if let clock = pulse.shown?.clock { TimeSpent(clock: clock) }
        }
        .fixedSize()
    }

    private struct Trails: ViewModifier {
        let pulse: BoardPulse?

        func body(content: Content) -> some View {
            if let shown = pulse?.shown, let session = pulse?.session { content.trailed(shown, Trail(session, shown: shown, waits: false)) } else { content }
        }
    }
}

/// 此刻在做什么的那几个字。要他看一眼的（没了动静、没送达、被打断）是粗的，别的一档淡墨。
private struct BoardDoing: View {
    let pulse: BoardPulse
    /// 只写得下一个状态词
    var brief = false
    @Environment(\.palette) private var palette

    var body: some View {
        if let quiet = pulse.shown?.quietSince {
            LiveText(style: SessionClock.Quiet(since: quiet)) { [ink = palette.ink] in Text($0).emphasis(.bold).foregroundStyle(ink) }
        } else if let handoff = pulse.handoff {
            HandoffLine(handoff: handoff).foregroundStyle(palette.ink2)
        } else if case .state(let shown) = pulse.word {
            Text(shown.label).emphasis(.bold).foregroundStyle(shown.labelTint(palette))
        } else if let shown = pulse.shown, let session = pulse.session {
            Text(verbatim: brief ? shown.label : SessionProgress.doing(session, shown: shown)).foregroundStyle(palette.ink2)
        }
    }
}

struct TimeSpent: View {
    let clock: SessionClock
    @Environment(\.palette) private var palette

    var body: some View {
        LiveText(style: clock.live(.span)) { [ink = palette.ink3] text in Text(text).foregroundStyle(ink) }
    }
}
