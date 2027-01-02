import CueStore
import SwiftUI


struct RailLine<Lead: View, Rest: View>: View {
    var height = Chrome.row
    var leadWidth = Chrome.icon
    @ViewBuilder let lead: Lead
    @ViewBuilder let rest: Rest

    var body: some View {
        HStack(spacing: Chrome.railGap) {
            lead.frame(width: leadWidth)
            HStack(spacing: Spacing.glyph) { rest }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.trailing, Chrome.railEdge)
        .frame(height: height)
        .contentShape(.rect)
    }
}

struct RailTool: View {
    let icon: Icon
    let help: LocalizedStringResource
    let action: () -> Void

    static var lead: CGFloat { RowMetrics.bleed - (ControlSize.compact.height - Chrome.icon) / 2 }

    var body: some View {
        Button(action: action) { Label { Text(verbatim: String(localized: help)) } icon: { Image(icon) } }
            .railTool()
            .help(Text(help))
    }
}

extension View {
    /// 侧栏底下那排钮的样子：只画图标（名字交给读屏），次要字的颜色，按下的底比图标宽一圈；点开菜单的钮（`Menu`）同一个样子。
    func railTool() -> some View { labelStyle(RailToolLabel()).menuStyle(ButtonMenu()).buttonStyle(PressStyle(.button)) }
}

private struct RailToolLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        Face(icon: configuration.icon).accessibilityElement(children: .ignore).accessibilityLabel { _ in configuration.title }
    }

    private struct Face<Icon: View>: View {
        let icon: Icon
        @Environment(\.palette) private var palette

        var body: some View {
            icon.font(Glyph.railTool).foregroundStyle(palette.ink2)
                .frame(width: ControlSize.compact.height, height: ControlSize.compact.height)
                .pressFace(.circle)
        }
    }
}

struct RailHome: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        let cue = workspace.cue, moving = workspace.lineup.moving
        HStack(spacing: Spacing.item) {
            tile(Text(verbatim: cue.name), selected: workspace.cueVisible) { workspace.toggleCue() } content: {
                CueAvatar(cue.beat, size: .card, plate: false, cue: cue).relaySpot(cue: workspace.cueVisible ? nil : .entry)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .topTrailing) { CueDot().padding(Spacing.group + Spacing.hair) }
            }
            tile(Text("进展"), selected: workspace.shownPane == .progress) { workspace.selectPane(.progress) } content: {
                Image(.task).font(Glyph.at(Self.glyph)).foregroundStyle(palette.signature)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .topTrailing) {
                        if moving > 0 {
                            Text(moving, format: .number).font(Typography.captionBold)
                                .foregroundStyle(TaskBoard.Column.advancing.countInk(palette)).counting(moving)
                                .padding(Spacing.group)
                        }
                    }
            }
            .accessibilityValue(moving > 0 ? Text("\(moving) 工作中") : Text(verbatim: ""))
        }
    }

    private func tile(_ title: Text, selected: Bool, action: @escaping () -> Void, @ViewBuilder content: () -> some View) -> some View {
        Button(action: action) {
            content()
                .frame(maxWidth: .infinity)
                .frame(height: Self.height)
                .modifier(TileSurface(selected: selected))
                .pressFace(.rect(cornerRadius: Radius.sheet))
        }
        .buttonStyle(PressStyle(.button))
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private static let height: CGFloat = 76
    private static let glyph: CGFloat = 30
}

private struct TileSurface: ViewModifier {
    let selected: Bool
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        if selected {
            content.paper(cornerRadius: Radius.sheet, lifted: true)
        } else {
            content.background(palette.frost, in: .rect(cornerRadius: Radius.sheet, style: .continuous))
        }
    }
}

/// 外层（`WideRail`）随窗口的摆法每变一次就重算一遍，给的动作（`open`）每次都是新的闭包：只比给的数据，不然整条会话条跟着重算；各行自己读 `Lineup`。
/// 动作在各调用处是固定的（只经工作区开会话），不参与比较。
struct RailSessions: View, Equatable {
    let marked: Set<String>
    /// 窗口里看得见的那一页（`WideRail.page`）：它那一行垫底。手机的侧栏盖着页，不给（在哪一格看底栏）。
    let page: Route?
    /// 等你的卡最多露几张，再多的收成一行、点开全露（点开过就一直全露，到点收起为止）；只多一张不收，一行换一张卡不值。
    /// nil 是全露。手机的侧栏给了：六张卡占掉半屏，项目被挤出第一屏。
    var waitingCap: Int?
    let open: (SessionState, SessionRailCell.Opening) -> Void
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(AppServices.self) private var services
    @Environment(\.afloat) private var afloat
    @State private var waitingUnfolded = false
    @State private var laterOpen = false
    @State private var trips = RailTrips()

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.marked == b.marked && a.page == b.page && a.waitingCap == b.waitingCap
    }

    private var expanded: Set<UUID> { services.settings.railOpenProjects }

    private func expand(_ change: (inout Set<UUID>) -> Void) {
        var open = expanded
        change(&open)
        if let live = workspace.catalog?.projects.map(\.id) { open.formIntersection(live) }
        services.settings.railOpenProjects = open
    }

    /// 点项目、从项目开新会话是去找会话的明确动作：会话没有事件可跟的家趁这时重列（不在每次回到前台列：Antigravity 列会话要联网）
    private func relist() {
        #if os(macOS)
        services.relistSessions()
        #endif
    }

    var body: some View {
        let rows = workspace.railRows
        let byProject = rows.byProject
        let cards = rows.waitCards
        let cap = waitingCap.flatMap { cards.count > $0 + 1 ? $0 : nil }, out = waitingUnfolded ? cards.count : cap ?? cards.count
        let motion = Motion.nudge
        ScrollView {
            VStack(spacing: Spacing.block) {
                if !rows.outages.isEmpty || !rows.waiting.isEmpty || !rows.laterCards.isEmpty {
                    // 浮着的那一条里卡没有投影，挨得近了连成一片
                    VStack(spacing: afloat ? Spacing.item : Spacing.tight) {
                        SectionHeader(Dotted(TaskBoard.Column.waiting.title), level: .rail, count: workspace.lineup.rail.waitingCount, countInk: TaskBoard.Column.waiting.countInk(palette))
                            .railGroupHeader().slid()
                        ForEach(rows.outages) { OutageCard(outage: $0, look: .rail).slid().transition(Motion.spatial(AnyTransition(.opacity.unslid()))) }
                        ForEach(cards.prefix(out)) { cell($0) }
                        if let cap {
                            RailFold(icon: waitingUnfolded ? .collapse : .expand, title: waitingUnfolded ? Text("收起") : Text("其他等你的"), count: waitingUnfolded ? nil : cards.count - cap, lead: Chrome.icon) {
                                withAnimation(motion) { waitingUnfolded.toggle() }
                            }
                            .slid()
                        }
                        if !rows.laterCards.isEmpty {
                            VStack(spacing: Spacing.hair) {
                                RailFold(icon: laterOpen ? .collapse : .expand, title: Text("稍后"), count: rows.laterCards.count, lead: Chrome.icon) { withAnimation(motion) { laterOpen.toggle() } }
                                if laterOpen {
                                    ForEach(rows.laterCards.flatMap(\.items)) { SessionRailCell(item: $0, selected: marked.contains($0.id), open: open) }
                                }
                            }
                            .transition(Motion.spatial(AnyTransition(.opacity.unslid())))
                        }
                    }
                    .transition(Motion.spatial(AnyTransition(.opacity.unslid())))
                }
                VStack(spacing: Spacing.hair) {
                    projectsHeader.slid()
                    ForEach(shownProjects(running: byProject)) { project in
                        let sessions = byProject[project.id] ?? []
                        VStack(spacing: Spacing.hair) {
                            projectRow(project, running: sessions.count { $0.pulse.isRunning }).slid()
                            if expanded.contains(project.id) { RailProjectSessions(project: project.id, waiting: Set(rows.waiting.map(\.id)), marked: marked, open: open) }
                        }
                        .modifier(RailGroupMoves(project: project.id))
                    }
                }
            }
            .railTrips(trips)
            .lineupStage(fades: true)
            .padding(.horizontal, RowMetrics.bleed)
            .safeAreaPadding(.bottom, Chrome.fade)
            .animation(motion, value: expanded)
        }
        .slidLane()
        .scrollIndicators(.hidden)
        .fades(.bottom)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .onChange(of: cards) { old, new in
            let stays = Set(new.map(\.id)), seen = { workspace.lineup.seen($0, in: nil) }
            trips.left(old.filter { !stays.contains($0.id) }, lit: { services.stage.lights[$0] != nil }, seen: seen)
            let were = Set(old.map(\.id))
            trips.came(new.prefix(out).filter { !were.contains($0.id) }, seen: seen)
        }
        .onChange(of: page) { _, route in
            if let id = workspace.catalog?.home(of: route), !expanded.contains(id) { expand { $0.insert(id) } }
        }
        .onChange(of: marked) { old, new in
            let opened = new.subtracting(old).subtracting(workspace.railRows.waiting.map(\.id))
            guard !opened.isEmpty else { return }
            let store = services.store
            workspace.attempt {
                for session in opened {
                    let project = try await store.sessionState(session)?.projectID ?? Project.defaultID
                    if !expanded.contains(project) { expand { $0.insert(project) } }
                }
            }
        }
    }

    private func cell(_ card: SessionRailRows.WaitCard) -> some View {
        RailWaitCard(items: card.items, marked: marked, open: open).slid()
            .transition(.asymmetric(insertion: AnyTransition(.offset(y: -Motion.Surface.shift).combined(with: .opacity).unslid()), removal: .opacity.animation(Motion.yield)))
    }

    private static let projectCap = 7

    private func shownProjects(running: [UUID: [SessionRailRows.Item]]) -> [Project] {
        let all = workspace.lineup.projects ?? [], home = workspace.catalog?.home(of: page)
        func kept(_ project: Project) -> Bool {
            running[project.id] != nil || project.isPinned || expanded.contains(project.id) || home == project.id
        }
        var room = Self.projectCap - all.count(where: kept)
        return all.filter { project in
            if kept(project) { return true }
            room -= 1
            return room >= 0
        }
    }

    private var projectsHeader: some View {
        let selected = page == .shelf
        return Button { workspace.selectPane(.projects) } label: {
            HStack(spacing: Spacing.glyph) {
                Text("项目").emphasis(selected ? .bold : nil).foregroundStyle(selected ? palette.ink : palette.ink3).lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(Typography.railHead)
            .railHeadInset()
            .frame(height: Chrome.row)
            .contentShape(.rect)
        }
        .buttonStyle(RowStyle(selected: selected))
        .accessibilityAddTraits(selected ? [.isHeader, .isSelected] : .isHeader)
    }

    private func projectRow(_ project: Project, running: Int) -> some View {
        RailProjectRow(project: project, running: running, selected: workspace.catalog?.home(of: page) == project.id, open: expanded.contains(project.id)) {
            relist()
            workspace.show(.project(project.id))
            expand { $0.insert(project.id) }
        } toggle: {
            expand { $0.formSymmetricDifference([project.id]) }
        } start: {
            relist()
            workspace.openNewSession(in: project.id)
        }
    }
}

/// 项目换了位：整组垫着毛玻璃一起走，让路的先变淡，字不叠着字
private struct RailGroupMoves: ViewModifier {
    let project: UUID
    @Environment(Workspace.self) private var workspace

    func body(content: Content) -> some View {
        let move = workspace.lineup.projectMove, moves = move.projects.contains(project)
        content.modifier(RailGroupTurn(turn: Double(move.turn), moves: moves)).animation(Motion.travel, value: move.turn).geometryGroup().slidLane().zIndex(moves ? 1 : 0)
    }
}

/// 淡下去、亮回来都由换位走到几成算出来，走到头就是原样。先变淡、走完再变回来的那版是两段动画，后一段打断前一段时偶尔丢掉，有一组就一直淡着。
private struct RailGroupTurn: ViewModifier, Animatable {
    /// 第几回换位，两回之间是走到几成
    var turn: Double
    let moves: Bool

    var animatableData: Double {
        get { turn }
        set { turn = newValue }
    }

    func body(content: Content) -> some View {
        let along = turn - turn.rounded(.down), away = max(0, min(along / 0.15, (1 - along) / 0.3, 1))
        content
            .background {
                if moves, away > 0 {
                    RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(.thickMaterial).padding(.horizontal, -RowMetrics.bleed).opacity(away).transition(.identity)
                }
            }
            .opacity(moves ? 1 : 1 - 0.82 * away)
    }
}

extension View {
    func railWaitingDot(hidden railHidden: Bool) -> some View { modifier(RailWaitingDot(railHidden: railHidden)) }
}

private struct RailWaitingDot: ViewModifier {
    let railHidden: Bool
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        let tally = workspace.cue.tally
        let dot: Color? = !railHidden ? nil : tally.asks > 0 ? palette.waiting : tally.reply > 0 ? palette.ink : nil
        content
            .cornerDot {
                if let dot { StatusDot(color: dot, rim: palette.desk).transition(Motion.pop) }
            }
            .animation(Motion.fade, value: dot)
            .accessibilityValue(dot == nil ? Text("") : Text("等你 \(tally.needsYou)"))
    }
}

extension View {
    func railGroupHeader() -> some View {
        padding(.bottom, Spacing.tight).railHeadInset().frame(maxWidth: .infinity, alignment: .bottomLeading).frame(height: Chrome.groupHeader, alignment: .bottom)
    }

    /// 会话条里分组标题的左沿。有板的会话条里它与卡的左沿是同一条线；浮着的那一条（手机的侧栏，`afloat`）里卡的两边伸出去了，
    /// 标题底下第一样东西是图标：图形在自己那一列里居中、两边各空着一截，标题贴着列的左沿就比图形靠外，往里收到图形的左沿。
    func railHeadInset() -> some View { modifier(RailHeadInset()) }
}

private struct RailHeadInset: ViewModifier {
    @Environment(\.afloat) private var afloat

    func body(content: Content) -> some View {
        content.padding(.horizontal, afloat ? Chrome.railEdge : 0)
    }
}
