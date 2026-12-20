import CueStore
import SwiftUI
import UniformTypeIdentifiers

/// 系统拖放只携带会话身份，不携带页面或选边状态；不提供纯文本表示，避免回复框把会话 id 当作用户输入。
nonisolated struct DraggedSession: Codable, Hashable, Sendable, Transferable {
    let sessionID: String
    static var transferRepresentation: some TransferRepresentation { CodableRepresentation(contentType: .cuepadSession) }
}

extension UTType {
    nonisolated static let cuepadSession = UTType(exportedAs: "\(AppIdentity.id).session", conformingTo: .data)
}

/// 项目底下的一行：一件任务（只有一条会话活着时）或任务里的一步（`step`，一组的子行）。点了进那条会话。
struct SessionRailCell: View, Equatable {
    enum Opening { case primary, beside }

    let item: SessionRailRows.Item
    let selected: Bool
    /// 一组底下的子行：名字写步骤（没有步骤的那条写任务名）
    var step = false
    /// 各调用处给的都只经工作区开会话、不随别的变，不参与比较（`==`）：换页、换会话时会话条整条随"哪一行亮"重算，
    /// 每行拿到的都是新闭包，按闭包算每一行都变了。
    let open: (SessionState, SessionRailCell.Opening) -> Void
    @Environment(\.palette) private var palette
    @Environment(Workspace.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static func == (a: Self, b: Self) -> Bool { a.item == b.item && a.selected == b.selected && a.step == b.step }

    var body: some View {
        label
            .contentShape(.rect)
            .modifier(RailTarget(item: item, selected: selected, row: true, holds: false, indent: Self.indent, open: open))
            .accessibilityLabel(live ? Text("\(spoken)，有活预览") : Text(verbatim: spoken))
            .accessibilityValue(Dotted(item.shown.label, project?.shownName, item.session.agentMark, item.pulse.fullContext?.help.spoken).spoken)
            .help(Dotted(title, project?.shownName, item.shown.label, item.doing, item.session.agentMark).visible)
    }

    static let indent: CGFloat = Chrome.icon / 2 + Spacing.tight + RowMetrics.bleed
    static let mark = Glyph.railMark

    private var title: String { step ? item.name.step ?? item.name.title : item.name.title }

    private var spoken: String { step ? Dotted(item.name.title, item.name.step).spoken : item.name.title }

    private var running: Bool { item.wait == nil && item.pulse.isRunning }

    private var live: Bool {
        #if os(macOS)
        workspace.hasLivePage(item.session.id)
        #else
        false
        #endif
    }

    private var project: Project? { workspace.catalog?.project(item.session.projectID ?? Project.defaultID) }

    private var label: some View {
        RailLine(leadWidth: Self.mark) {
            RailMark(running: running, ended: item.ended)
        } rest: {
            Text(verbatim: title)
                .emphasis(selected ? .bold : nil)
                .foregroundStyle(item.ended ? palette.ink3 : item.resting ? palette.ink2 : palette.ink)
                .lineLimit(1)
                .font(Typography.railChild)
            Spacer(minLength: Spacing.item)
            if live { Image(.livePreview).font(Glyph.small).foregroundStyle(palette.ink3).readerHidden(true).transition(.opacity) }
            SessionRailReadout(item: item)
        }
        .animation(Motion.fade, value: live)
    }
}

/// 项目底下一行的行首记号：在跑、结束了，歇着的不画。
struct RailMark: View {
    let running: Bool
    let ended: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if running {
                BoardLaneMark(column: .advancing, size: SessionRailCell.mark).transition(Motion.pop(reduceMotion: reduceMotion))
            } else if ended {
                StateGlyph(status: .ended).font(Glyph.at(SessionRailCell.mark)).transition(Motion.pop(reduceMotion: reduceMotion))
            }
        }
        .animation(Motion.fade, value: running)
        .animation(Motion.fade, value: ended)
    }
}

/// 会话条顶上等你的一张卡（`SessionRailRows.waitCards`）：一件任务一张。第一行是任务名与等了多久，下面每个在等你的步骤一行，
/// 写它问你的那句（`line`）；步骤名在悬停提示与读屏里。整张卡点进最先等你的那一步，其余各行点进各自的会话；同看板等你列的卡（`BoardWaitCard`）一套分法，
/// 看板放得下，那里步骤名与问的那句都写。
struct RailWaitCard: View, Equatable {
    let items: [SessionRailRows.Item]
    let marked: Set<String>
    let open: (SessionState, SessionRailCell.Opening) -> Void
    @Environment(\.palette) private var palette
    @Environment(Workspace.self) private var workspace
    @Environment(\.afloat) private var afloat
    #if os(macOS)
    @State private var hovering = false
    #endif

    nonisolated static func == (a: Self, b: Self) -> Bool { a.items == b.items && a.marked == b.marked }

    private var first: SessionRailRows.Item { items[0] }
    private var selected: Bool { items.contains { marked.contains($0.id) } }

    var body: some View {
        card
            .modifier(RailTarget(item: first, selected: selected, row: false, holds: items.count > 1, indent: 0, open: open))
            #if os(macOS)
            .overlay(alignment: .topTrailing) {
                if let finishing {
                    RailHoverTool(finishing.title, finishing.icon, action: finishing.run)
                        .padding(.trailing, Spacing.group - RailHoverTool.overhang).padding(.top, Spacing.item - RailHoverTool.overhang / 2)
                        .transition(.opacity)
                }
            }
            .onHover { hovering = $0 }
            .presetHover($hovering)
            .animation(Motion.fade, value: hovering)
            #endif
            .accessibilityLabel(Text(verbatim: Dotted(first.name.title, first.name.step).spoken))
            .accessibilityValue(Dotted(first.shown.label, project?.shownName, said(first), first.session.agentMark).spoken)
            .accessibilityActions {
                ForEach(items.dropFirst()) { item in
                    Button(String(localized: "打开 \(item.name.step ?? item.name.title)")) { open(item.session, .primary) }
                }
            }
            .help(Dotted(first.name.title, first.name.step, project?.shownName, first.shown.label, said(first) ?? first.doing, first.session.model.map(ModelName.short), first.session.agentMark).visible)
    }

    private var project: Project? { workspace.catalog?.project(first.session.projectID ?? Project.defaultID) }

    private var finishing: RowAction? {
        #if os(macOS)
        guard hovering, first.shown.status == .awaitsReply else { return nil }
        return SessionActions.complete(first.session, task: first.task, in: workspace)
        #else
        return nil
        #endif
    }

    /// 浮着的那一条里卡的两边伸到与选中行的底同宽（`RowMetrics.bleed`）：没有板托着，卡比它底下那行的底窄一圈像没对齐。
    /// 伸出去的那一圈就是卡的内边距，卡里的图标、字、行尾与卡外各行同列；会话条的板上卡不伸，内边距从图标那一列里让出来，字仍从同一条线起。
    private var outset: CGFloat { afloat ? RowMetrics.bleed : 0 }
    private var inset: CGFloat { afloat ? 0 : Spacing.item }
    /// 卡里各行行首图标那一列的宽与它后面的间隔：各行同一列，图标上下对正；连同内边距是 `RailLine` 的图标列加间隔。
    private var lead: CGFloat { Chrome.icon - inset / 2 }
    private var gap: CGFloat { Spacing.item - inset / 2 }

    private var card: some View {
        VStack(alignment: .leading, spacing: Spacing.tight) {
            HStack(alignment: .firstTextBaseline, spacing: gap) {
                StateGlyph(status: first.shown.status).font(Glyph.at(SessionRailCell.mark)).frame(width: lead)
                Text(verbatim: first.name.title)
                    .emphasis(selected ? .bold : nil).foregroundStyle(palette.ink).lineLimit(1)
                    .font(Typography.railTitle)
                Spacer(minLength: 0)
                SessionRailTime(item: first).font(Typography.railNote).fixedSize().opacity(finishing == nil ? 1 : 0)
            }
            askLine(first) {
                if let project { ProjectGlyph(project: project, size: Glyph.railCard) }
            }
            ForEach(items.dropFirst()) { item in
                RailWaitPart(item: item, open: open) {
                    askLine(item) { StateGlyph(status: item.shown.status).font(Glyph.at(SessionRailCell.mark)) }
                }
                #if os(macOS)
                .help(Dotted(item.name.step, item.shown.label, said(item)).visible)
                #endif
            }
        }
        .padding(inset + outset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .rowContainer(RoundedRectangle(cornerRadius: Radius.card, style: .continuous), padding: inset + outset)
        .modifier(CardSurface(afloat: afloat))
        .overlay { if selected { RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(palette.ink2, lineWidth: 1.5) } }
        .padding(.horizontal, -outset)
        .contentShape(.rect)
    }

    private func askLine(_ item: SessionRailRows.Item, @ViewBuilder glyph: () -> some View) -> some View {
        HStack(spacing: gap) {
            glyph().frame(width: lead)
            Text(verbatim: line(item)).foregroundStyle(palette.ink3)
            Spacer(minLength: Spacing.item)
            if let agent = item.session.agent.known { agent.mark.image.font(Glyph.row).foregroundStyle(palette.ink2).readerHidden(true) }
        }
        .font(Typography.railNote)
        .lineLimit(1)
    }

    /// 一步那一行：它问你的那句；没有话可写时（出错、中断）写步骤名，再没有写项目名，行不空着。
    private func line(_ item: SessionRailRows.Item) -> String { said(item) ?? item.name.step ?? project?.shownName ?? "" }

    /// 它问你的那句：在问的是问题，停下来留给你的是它最后那句回复；出错、中断的那句回复是出事之前的，不算。
    private func said(_ item: SessionRailRows.Item) -> String? {
        item.wait == .asks || item.session.runtimeState == .known(.settled) ? item.ask : nil
    }
}

/// 等你的卡里第二件起的那一行：点它进自己的会话，悬停、按下的底只在这一行。
private struct RailWaitPart<Label: View>: View {
    let item: SessionRailRows.Item
    let open: (SessionState, SessionRailCell.Opening) -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button { open(item.session, beside ? .beside : .primary) } label: { label.contentShape(.rect) }
            .buttonStyle(RowStyle())
            .contextMenu { SessionActions(session: item.session, task: item.task) }
            .relaySpot(session: item.id, row: .rail)
    }

    private var beside: Bool {
        #if os(macOS)
        NSApp.currentEvent?.modifierFlags.contains(.command) == true
        #else
        false
        #endif
    }
}

/// 会话条上点进一条会话的那一块（项目底下的一行、等你的卡）：怎么点、长按与右键的菜单、拖去并排、Cue 接力落点、读屏。
private struct RailTarget: ViewModifier {
    let item: SessionRailRows.Item
    let selected: Bool
    /// 项目底下的行（选中时垫底）；否则是等你的卡（卡自己画选中的框）
    let row: Bool
    /// 卡里还有点进别的会话的行（`RailWaitPart`）：卡本身不做成钮（钮里的钮点不到），点空处进这一条
    let holds: Bool
    let indent: CGFloat
    let open: (SessionState, SessionRailCell.Opening) -> Void
    @Environment(Workspace.self) private var workspace

    func body(content: Content) -> some View {
        control(content)
            .contextMenu { SessionActions(session: item.session, task: item.task) }
            .accessibilityActions { SessionActions(session: item.session, task: item.task) }
            .contentShape(.dragPreview, .rect(cornerRadius: Radius.row))
            #if os(iOS)
            .draggable(DragLift.carry(DraggedSession(sessionID: item.id), as: wide, workspace: workspace))
            #else
            .draggable(DraggedSession(sessionID: item.id))
            .reportsWideDrag(wide)
            #endif
            .padding(.leading, indent)
            .relaySpot(session: item.id, row: .rail)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("session-rail-\(item.id)")
    }

    private var wide: WideDrag { .pane(.session(SessionRoute(id: SessionState.recordID(sessionID: item.id), sessionID: item.id))) }

    @ViewBuilder private func control(_ content: Content) -> some View {
        #if os(macOS)
        let beside = { NSApp.currentEvent?.modifierFlags.contains(.command) == true }
        if holds {
            content
                .modifier(PressFeedback(pressed: false, kind: .button))
                .onTapGesture { open(item.session, beside() ? .beside : .primary) }
                .accessibilityElement(children: .ignore).accessibilityAddTraits(.isButton).accessibilityAction { open(item.session, .primary) }
        } else {
            let button = Button { open(item.session, beside() ? .beside : .primary) } label: { content }
            if row { button.buttonStyle(RowStyle(selected: selected)) } else { button.buttonStyle(PressStyle(.button)) }
        }
        #else
        content
            .row(selected: selected && row)
            .gesture(SessionTap { open(item.session, $0 ? .beside : .primary) })
            .focusable(interactions: .activate)
            .onKeyPress(.space) { open(item.session, .primary); return .handled }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open(item.session, .primary) }
        #endif
    }
}

/// 等你的卡垫什么：会话条的板上是一张淡黄的纸；浮着的那一条里（`afloat`）是一层霜，底下的颜色透上来。
private struct CardSurface: ViewModifier {
    let afloat: Bool
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content.paper(cornerRadius: Radius.card, lifted: !afloat, wash: afloat ? palette.frost : TaskBoard.Column.waiting.paper(palette))
    }
}

struct SessionRailReadout: View {
    let item: SessionRailRows.Item
    @Environment(\.palette) private var palette

    var body: some View {
        Group {
            switch item.pulse.word {
            case .state(let shown): Text(shown.label).emphasis(.bold).foregroundStyle(shown.labelTint(palette))
            case .context(let meter): ContextFact(meter: meter)
            case nil: SessionRailTime(item: item)
            }
        }
        .font(Typography.railNote)
        .lineLimit(1)
        .fixedSize()
        .animation(Motion.fade, value: item.pulse.word)
    }
}

private struct SessionRailTime: View {
    let item: SessionRailRows.Item
    @Environment(\.palette) private var palette

    var body: some View {
        if let cache = item.cache, cache.warmUntil != nil {
            Moments(next: cache.nextTick(after:)) { now in
                if let left = cache.minutesLeft(at: now) {
                    (cache.estimated == true ? Text("缓存约 \(left)m 过期") : Text("缓存 \(left)m 过期")).foregroundStyle(palette.ink3)
                } else {
                    waited
                }
            }
        } else {
            waited
        }
    }

    @ViewBuilder private var waited: some View {
        if let clock = item.shown.clock {
            LiveText(style: clock.live(.span)) { Text($0).foregroundStyle(palette.ink3) }
        }
    }
}

extension SessionRailRows.Item {
    var shown: SessionShown { pulse.shown ?? SessionShown(status: .unknown) }

    var resting: Bool { wait == nil && pulse.tier == .resting }

    var ended: Bool { wait == nil && shown.status == .ended }

    var ask: String? { SessionProgress.firstLine(wait == .asks ? session.question?.displayText ?? session.detail : session.lastReply) }

    var doing: String? { SessionProgress.firstLine(session.detail) ?? SessionProgress.firstLine(session.lastReply) }
}
