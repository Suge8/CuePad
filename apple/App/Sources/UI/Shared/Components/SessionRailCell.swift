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

struct SessionRailCell: View, Equatable {
    enum Opening { case primary, beside }

    let item: SessionRailRows.Item
    let selected: Bool
    var compact = false
    /// 各调用处给的都只经工作区开会话、不随别的变，不参与比较（`==`）：换页、换会话时会话条整条随"哪一行亮"重算，
    /// 每行拿到的都是新闭包，按闭包算每一行都变了。
    let open: (SessionState, SessionRailCell.Opening) -> Void
    @Environment(\.palette) private var palette
    @Environment(Workspace.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.afloat) private var afloat
    #if os(macOS)
    @State private var hovering = false
    #endif

    nonisolated static func == (a: Self, b: Self) -> Bool { a.item == b.item && a.selected == b.selected && a.compact == b.compact }

    var body: some View {
        control
            .contextMenu { menu }
            .accessibilityActions { menu }
            .contentShape(.dragPreview, .rect(cornerRadius: Radius.row))
            #if os(iOS)
            .draggable(DragLift.carry(DraggedSession(sessionID: item.id), as: wide, workspace: workspace))
            #else
            .draggable(DraggedSession(sessionID: item.id))
            .reportsWideDrag(wide)
            #endif
            .padding(.leading, compact ? Self.indent : 0)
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
            .relaySpot(session: item.id, row: .rail)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityLabel(live ? Text("\(spokenName)，有活预览") : Text(verbatim: spokenName))
            .accessibilityValue(Dotted(item.shown.label, project?.shownName, item.session.agentMark, item.pulse.fullContext?.help.spoken).spoken)
            .accessibilityIdentifier("session-rail-\(item.id)")
            .help(help)
    }

    private var wide: WideDrag { .pane(.session(SessionRoute(id: SessionState.recordID(sessionID: item.id), sessionID: item.id))) }

    private var running: Bool { item.wait == nil && item.pulse.isRunning }

    private var live: Bool {
        #if os(macOS)
        compact && workspace.hasLivePage(item.session.id)
        #else
        false
        #endif
    }

    static let indent: CGFloat = Chrome.icon / 2 + Spacing.tight + RowMetrics.bleed
    static let mark = Glyph.railMark

    private var help: String { Dotted(item.name.title, item.name.step, project?.shownName, item.shown.label, item.ask ?? item.doing, item.session.agentMark).visible }

    private var spokenName: String { Dotted(item.name.title, item.name.step).spoken }

    private var project: Project? { workspace.catalog?.project(item.session.projectID ?? Project.defaultID) }

    @ViewBuilder private var control: some View {
        #if os(macOS)
        let button = Button { open(item.session, (NSApp.currentEvent?.modifierFlags.contains(.command) == true) ? .beside : .primary) } label: { label }
        if compact { button.buttonStyle(RowStyle(selected: selected)) } else { button.buttonStyle(PressStyle(.button)) }
        #else
        label
            .row(selected: selected && compact)
            .gesture(SessionTap { open(item.session, $0 ? .beside : .primary) })
            .focusable(interactions: .activate)
            .onKeyPress(.space) { open(item.session, .primary); return .handled }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open(item.session, .primary) }
        #endif
    }

    @ViewBuilder private var menu: some View {
        SessionActions(session: item.session, task: item.task)
    }

    private var label: some View {
        Group {
            if compact {
                RailLine(leadWidth: Self.mark) {
                    ZStack {
                        if running {
                            BoardLaneMark(column: .advancing, size: Self.mark).transition(Motion.pop(reduceMotion: reduceMotion))
                        } else if item.ended {
                            StateGlyph(status: .ended).font(Glyph.at(Self.mark)).transition(Motion.pop(reduceMotion: reduceMotion))
                        }
                    }
                    .animation(Motion.fade, value: running)
                    .animation(Motion.fade, value: item.ended)
                } rest: {
                    name(step: true).font(Typography.railChild)
                    Spacer(minLength: Spacing.item)
                    if live { Image(.livePreview).font(Glyph.small).foregroundStyle(palette.ink3).readerHidden(true).transition(.opacity) }
                    SessionRailReadout(item: item)
                }
                .animation(Motion.fade, value: live)
            } else {
                card
            }
        }
        .contentShape(.rect)
    }

    private var finishing: RowAction? {
        #if os(macOS)
        guard hovering, !compact, item.shown.status == .awaitsReply else { return nil }
        return SessionActions.complete(item.session, task: item.task, in: workspace)
        #else
        return nil
        #endif
    }

    /// 单行（项目底下）里步骤接在名字后面；卡里步骤写在第二行（`card`）。
    private func name(step: Bool) -> some View {
        Text(name: item.name.title, step: step ? item.name.step : nil, font: Typography.railNote, ink: palette.ink3)
            .emphasis(selected ? .bold : nil)
            .foregroundStyle(item.ended ? palette.ink3 : item.resting ? palette.ink2 : palette.ink)
            .lineLimit(1)
    }

    /// 浮着的那一条里卡的两边伸到与选中行的底同宽（`RowMetrics.bleed`）：没有板托着，卡比它底下那行的底窄一圈像没对齐。
    /// 伸出去的那一圈就是卡的内边距，卡里的图标、字、行尾与卡外各行同列；会话条的板上卡不伸，内边距从图标那一列里让出来，字仍从同一条线起。
    private var outset: CGFloat { afloat ? RowMetrics.bleed : 0 }
    private var inset: CGFloat { afloat ? 0 : Spacing.item }
    /// 卡里两行行首图标那一列的宽与它后面的间隔：两行同一列，图标上下对正；连同内边距是 `RailLine` 的图标列加间隔。
    private var lead: CGFloat { Chrome.icon - inset / 2 }
    private var gap: CGFloat { Spacing.item - inset / 2 }

    private var card: some View {
        VStack(alignment: .leading, spacing: Spacing.tight) {
            HStack(alignment: .firstTextBaseline, spacing: gap) {
                if item.wait != nil { StateGlyph(status: item.shown.status).font(Glyph.at(Self.mark)).frame(width: lead) }
                name(step: false).font(Typography.railTitle)
                Spacer(minLength: 0)
                SessionRailTime(item: item).font(Typography.railNote).fixedSize().opacity(finishing == nil ? 1 : 0)
            }
            HStack(spacing: gap) {
                if let project { ProjectGlyph(project: project, size: Glyph.railCard).frame(width: lead) }
                if let place = Dotted(project?.shownName, item.name.step).nonEmpty { Text(verbatim: place.visible).foregroundStyle(palette.ink3) }
                Spacer(minLength: Spacing.item)
                if let model = item.session.model { Text(verbatim: ModelName.short(model)).foregroundStyle(palette.ink3).layoutPriority(1) }
                if let agent = item.session.agent.known { agent.mark.image.font(Glyph.row).foregroundStyle(palette.ink2).readerHidden(true) }
            }
            .font(Typography.railNote)
            .lineLimit(1)
        }
        .padding(inset + outset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CardSurface(afloat: afloat))
        .overlay { if selected { RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(palette.ink2, lineWidth: 1.5) } }
        .padding(.horizontal, -outset)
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

private struct SessionRailReadout: View {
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
