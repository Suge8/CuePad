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
    @Environment(Workspace.self) private var workspace

    nonisolated static func == (a: Self, b: Self) -> Bool { a.item == b.item && a.selected == b.selected && a.step == b.step }

    var body: some View {
        Face(item: item, selected: selected, step: step, live: live)
            .contentShape(.rect)
            .modifier(RailTarget(item: item, selected: selected, row: true, holds: false, indent: Self.indent, open: open))
            .accessibilityLabel(live ? Text("\(spoken)，有预览") : Text(verbatim: spoken))
            .accessibilityValue(Dotted(item.shown.label, project?.shownName, item.session.agentMark, item.pulse.fullContext?.help.spoken).spoken)
            .help(Dotted(item.title(step: step), project?.shownName, item.shown.label, item.doing, item.session.agentMark).visible)
    }

    static let indent: CGFloat = Chrome.icon / 2 + Spacing.tight + RowMetrics.bleed
    static let mark = Glyph.railMark
    static let height = Chrome.row
    /// 名字从那块底（`ground`）的左沿往里多远
    static let titleSpot = RowMetrics.bleed + mark + Chrome.railGap
    /// 行按下时那块底：从缩进处起，两边各伸出一圈
    static let margins = EdgeInsets(top: 0, leading: indent - RowMetrics.bleed, bottom: 0, trailing: -RowMetrics.bleed)
    static func ground(_ frame: CGRect) -> CGRect {
        CGRect(x: frame.minX + margins.leading, y: frame.minY, width: frame.width - margins.leading - margins.trailing, height: frame.height)
    }

    private var spoken: String { step ? Dotted(item.name.title, item.name.step).spoken : item.name.title }

    private var live: Bool {
        #if os(macOS)
        workspace.hasLivePage(item.session.id)
        #else
        false
        #endif
    }

    private var project: Project? { workspace.catalog?.project(item.session.projectID ?? Project.defaultID) }

    /// 这一行长什么样，不带点按：卡收成一行落下来的那一份（`RailTrips`）画的也是它。
    struct Face: View {
        let item: SessionRailRows.Item
        let selected: Bool
        let step: Bool
        let live: Bool
        /// 只有名字：正在落下来的那一份，状态与时间落定后由真的那一行写
        var bare = false
        @Environment(\.palette) private var palette

        var body: some View {
            RailLine(leadWidth: SessionRailCell.mark) {
                if !bare { AgentGrain(agent: item.session.agent, shown: item.shown, side: SessionRailCell.mark).changeRing(item.task?.id) }
            } rest: {
                Text(verbatim: item.title(step: step))
                    .emphasis(selected ? .bold : nil)
                    .foregroundStyle(item.ended ? palette.ink3 : item.resting ? palette.ink2 : palette.ink)
                    .lineLimit(1)
                    .font(Typography.railChild)
                Spacer(minLength: Spacing.item)
                if live { Image(.livePreview).font(Glyph.small).foregroundStyle(palette.ink3).readerHidden(true).transition(.opacity) }
                if !bare { SessionRailReadout(item: item) }
            }
            .animation(Motion.fade, value: live)
        }
    }
}

/// 会话条顶上等你的一张卡（`SessionRailRows.waitCards`）：一件任务一张。第一行是任务名与等了多久，下面每个在等你的步骤一行，
/// 写它问你的那句（`line`）；步骤名在悬停提示与读屏里。最先等你的那一步是什么状态，底下就起什么颜色的浪，不另画状态记号。
/// 整张卡点进最先等你的那一步，其余各行点进各自的会话；同看板等你列的卡（`BoardWaitCard`）一套分法，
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
            .accessibilityValue(Dotted(first.shown.label, project?.shownName, first.ask, first.session.agentMark).spoken)
            .accessibilityActions {
                ForEach(items.dropFirst()) { item in
                    Button(String(localized: "打开 \(item.name.step ?? item.name.title)")) { open(item.session, .primary) }
                }
            }
            .help(Dotted(first.name.title, first.name.step, project?.shownName, first.shown.label, first.ask ?? first.doing, first.session.model.map(ModelName.short), first.session.agentMark).visible)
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
    /// 伸出去的那一圈就是卡的内边距，行尾与卡外各行同列；会话条的板上卡不伸。
    static func outset(_ afloat: Bool) -> CGFloat { afloat ? RowMetrics.bleed : 0 }
    static let edge = RowMetrics.bleed + Chrome.railEdge
    /// 触屏的字大一档，行与行、字与卡边跟着多空一点
    static let gap = RailInput.touch ? Spacing.glyph : Spacing.tight
    fileprivate static let head: CGFloat = RailInput.touch ? 14 : edge
    /// 名字那一行的左端、半高处从卡的左上角往里多远（浮着的那一条里；会话条都是浮着的）
    static let titleSpot = CGPoint(x: edge, y: head + RowMetrics.height / 4)

    private var card: some View {
        let edge = Self.edge
        return Face(items: items, selected: selected, yields: finishing != nil, open: open)
            .rowContainer(RoundedRectangle(cornerRadius: Radius.card, style: .continuous), padding: edge)
            .modifier(CardSurface(afloat: afloat))
            .overlay { if selected { RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(palette.ink2, lineWidth: 1.5) } }
            .changeLight(first.task?.id, radius: Radius.card)
            .modifier(RailLeaves(work: first.task?.id))
            .railSpot(first.task.map { .card($0.id) })
            .pressFace(.rect(cornerRadius: Radius.card))
            .padding(.horizontal, -Self.outset(afloat))
    }

    /// 底下给浪留的空，与浪自己多高
    fileprivate static let shore: CGFloat = 2
    static let waves: CGFloat = 58

    /// 卡上写的字与底下的浪，不带纸与点按：卡收成一行落下去的那一份（`RailTrips`）画的也是它。
    struct Face: View {
        let items: [SessionRailRows.Item]
        let selected: Bool
        /// 时间让给悬停出来的那颗钮
        var yields = false
        var open: (SessionState, SessionRailCell.Opening) -> Void = { _, _ in }
        @Environment(\.palette) private var palette
        @Environment(\.afloat) private var afloat
        @Environment(Workspace.self) private var workspace

        var body: some View {
            let first = items[0], project = workspace.catalog?.project(first.session.projectID ?? Project.defaultID)
            VStack(alignment: .leading, spacing: RailWaitCard.gap) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                    Text(verbatim: first.name.title)
                        .emphasis(selected ? .bold : nil).foregroundStyle(palette.ink).lineLimit(1)
                        .font(Typography.railTitle)
                    Spacer(minLength: 0)
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
                        AgentMark(session: first.session, font: Typography.railNote, named: false)
                        SessionRailTime(item: first).font(Typography.railNote).fixedSize()
                    }
                    .opacity(yields ? 0 : 1)
                }
                RailAskLine(item: first, project: project, leads: true)
                ForEach(items.dropFirst()) { item in
                    RailWaitPart(item: item, open: open) { RailAskLine(item: item, project: project) }
                    #if os(macOS)
                    .help(Dotted(item.name.step, item.shown.label, item.ask).visible)
                    #endif
                }
            }
            .railWaitWaves(first.shown, of: first.session.id)
        }
    }
}

extension View {
    /// 会话条上等你的卡：字四周留多少、底下的浪
    func railWaitWaves(_ shown: SessionShown, of id: UUID) -> some View {
        padding(.horizontal, RailWaitCard.edge).padding(.vertical, RailWaitCard.head).padding(.bottom, RailWaitCard.shore)
            .frame(maxWidth: .infinity, alignment: .leading)
            .waves(shown, of: id, radius: Radius.card, depth: RailWaitCard.waves, surges: true)
    }
}

/// 等你的卡里的一行话。项目图标只在第一行，领着那句话；其余几行直接写字
private struct RailAskLine: View {
    let item: SessionRailRows.Item
    let project: Project?
    var leads = false
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
            if leads, let project { ProjectGlyph(project: project, size: Glyph.railCard).padding(.horizontal, -ProjectGlyph.margin / 2) }
            Text(line).foregroundStyle(palette.ink3).multilineTextAlignment(.leading)
            Spacer(minLength: Spacing.item)
            // 头一件的在时间旁边
            if !leads { AgentMark(session: item.session, font: Typography.railNote, named: false).readerHidden(true) }
        }
        .font(Typography.railNote)
        .lineLimit(1).truncationMode(.tail)
    }

    /// 只写一样东西：它等你什么。问了你的、有新回复的写那句话；没有话的（出错、被打断）写出了什么事，同看板。
    /// 写不出就退到项目名的那版，一列里有的是问题、有的是「默认」，被问“怎么样设计才合理”；是哪个项目只由图标说。
    private var line: AttributedString {
        item.ask.map { AttributedString($0) } ?? item.shown.sentence(leads ? nil : item.name.step, tint: item.shown.labelTint(palette), bold: Typography.railHead)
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
            .relaySpot(session: item.id, radius: Radius.row, margins: EdgeInsets())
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
    @Environment(\.afloat) private var afloat

    /// 卡的纸比它排版的框宽出这么多
    private var bleed: CGFloat { RailWaitCard.outset(afloat) }

    func body(content: Content) -> some View {
        control(content)
            .contextMenu { SessionActions(session: item.session, task: item.task) }
            .accessibilityActions { SessionActions(session: item.session, task: item.task) }
            .contentShape(.dragPreview, .rect(cornerRadius: Radius.row))
            #if os(iOS)
            .onDrag { DragLift.provider(DraggedSession(sessionID: item.id), as: wide, workspace: workspace) }
            #else
            .draggable(DraggedSession(sessionID: item.id))
            .reportsWideDrag(wide)
            #endif
            .padding(.leading, indent)
            .relaySpot(session: item.id, radius: row ? Radius.row : Radius.card, margins: row ? SessionRailCell.margins : EdgeInsets(top: 0, leading: -bleed, bottom: 0, trailing: -bleed))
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

/// 等你的卡垫什么：会话条的板上是一张纸；浮着的那一条里（`afloat`）是一层霜，底下的颜色透上来。
struct CardSurface: ViewModifier {
    let afloat: Bool
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content.paper(cornerRadius: Radius.card, lifted: !afloat, wash: afloat ? palette.frost : nil)
    }
}

struct SessionRailReadout: View {
    let item: SessionRailRows.Item
    @Environment(\.palette) private var palette

    private var shows: String {
        item.pulse.word?.label ?? (item.pulse.fullContext == nil ? "time" : "context")
    }

    var body: some View {
        TurnCell(shows: shows, alignment: .trailing) {
            if let shown = item.pulse.word {
                Text(shown.label).emphasis(.bold).foregroundStyle(shown.labelTint(palette))
            } else if let meter = item.pulse.fullContext {
                ContextFact(meter: meter)
            } else if let resumes = item.shown.resumes {
                Text(verbatim: resumes).foregroundStyle(palette.ink3)
            } else {
                SessionRailTime(item: item)
            }
        }
        .font(Typography.railNote)
        .lineLimit(1)
        .fixedSize()
    }
}

private struct SessionRailTime: View {
    let item: SessionRailRows.Item
    @Environment(\.palette) private var palette

    var body: some View {
        if let cache = item.cache, cache.warmUntil != nil {
            Moments(next: cache.nextTick(after:)) { now in
                if let left = cache.minutesLeft(at: now) {
                    (cache.estimated == true ? Text("缓存约 \(left)m 过期") : Text("缓存 \(left)m 过期")).foregroundStyle(palette.ink3).counting(left).transition(.opacity)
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
    func title(step: Bool) -> String { step ? name.step ?? name.title : name.title }

    var shown: SessionShown { pulse.shown ?? SessionShown(status: .unknown) }

    var resting: Bool { wait == nil && pulse.tier == .resting }

    var ended: Bool { wait == nil && shown.status == .ended }

    var ask: String? { session.awaited?.line }

    var doing: String? { SessionProgress.firstLine(session.detail) ?? SessionProgress.firstLine(session.lastReply) }
}
