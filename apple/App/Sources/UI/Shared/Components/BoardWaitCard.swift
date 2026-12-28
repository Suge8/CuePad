import CueStore
import SwiftUI

/// 等你的一件任务，一张卡，看板的列里、手机的总览里、Cue 举着的（`CueDeck`）同一种：要你定的那一句是主角，哪件任务、等了多久坐在底下的光上
/// （`StateGlow`，最先等你的那一步是什么状态就是什么光）；状态不再写字，光的颜色说了，读屏照念。同一件里别的步骤也在问你的一步一块，块与块之间一道发丝线；
/// 还在跑的步骤写一行。点卡进最先等你的那一步，点其余的块进各自的会话；整张卡点得进去，不另画按钮。
struct BoardWaitCard: View {
    let held: TaskBoard.Held
    let project: Project?
    let place: Place
    @Environment(Workspace.self) private var workspace

    enum Place: Equatable {
        /// 四列里等你的那一列；`lead`：排在最前的一张，那一句写得最大、光最亮
        case column(lead: Bool)
        /// 手机的总览
        case overview(lead: Bool)
        /// Cue 在天上举着：只写最先等你的那一步
        case held

        var leads: Bool {
            switch self {
            case .column(let lead), .overview(let lead): lead
            case .held: true
            }
        }

        var isColumn: Bool { if case .column = self { true } else { false } }
    }

    var body: some View {
        link { BoardWaitFace(held: held, project: project, place: place) }
            .contextMenu { menu }
            .boardDim(project: held.project)
    }

    private var spoken: String {
        let moment = workspace.services.speech
        let asks = held.asks.map { ask in
            Dotted(ask.agent.name(at: moment).step, workspace.shown(ask.agent).label, ask.session.awaited?.line).spoken
        }
        let running = held.running.map { Dotted(BoardWaitAside.step(of: $0, at: moment), workspace.shown($0).label).spoken }
        return Dotted(held.agent.name(at: moment).title, asks.joined(separator: "，"), running.joined(separator: "，")).spoken
    }

    private func link(@ViewBuilder _ label: () -> some View) -> some View {
        let label = label()
        return BoardLink(to: held.session, role: place != .held && (held.asks.count > 1 || !held.running.isEmpty) ? .holder : .card) {
            #if os(macOS)
            Moments(next: SessionClock.Waited(since: held.session.stateSince).discreteInput(after:)) { now in label.help(tip(at: now)) }
            #else
            label
            #endif
        }
        .accessibilityLabel(spoken)
        .accessibilityActions {
            ForEach(held.asks.dropFirst().map(\.agent) + held.running, id: \.state.sessionID) { agent in
                Button(String(localized: "打开 \(BoardWaitAside.step(of: agent, at: workspace.services.speech))")) {
                    workspace.openSession(agent.state.id, sessionID: agent.state.sessionID)
                }
            }
            menu
        }
        .completionAsks(claiming: held.item.task.id)
    }

    @ViewBuilder private var menu: some View {
        CardActions(card: held.item.task, opens: true, session: held.session)
    }

    #if os(macOS)
    private func tip(at now: Date) -> String {
        let first = held.asks[0]
        return Dotted(
            workspace.catalog?.project(held.project)?.shownName, first.session.awaited?.line ?? workspace.shown(first.agent).label,
            SessionClock.Waited(since: held.session.stateSince).format(now)
        ).visible
    }
    #endif
}

/// 从上到下：要你定的那一句，同一件里别的步骤，哪件任务、等了多久。
private struct BoardWaitFace: View {
    let held: TaskBoard.Held
    let project: Project?
    let place: BoardWaitCard.Place
    @Environment(Workspace.self) private var workspace

    private var lead: Bool { place.leads }
    /// 列里的跟着旁边几列的卡，别处的大一档
    private var radius: CGFloat { place.isColumn ? lead ? Radius.sheet : Radius.card : lead ? Radius.field : Radius.sheet }

    var body: some View {
        let glow = StateGlow(shown: workspace.shown(held.asks[0].agent), radius: radius, strong: lead)
        if place == .held {
            words.stacked(.words)
                .background { Color.clear.background { glow }.paper(cornerRadius: radius, lifted: true).stacked(.sheet) }
                .contentShape(.rect(cornerRadius: radius))
        } else {
            words
                .background { glow }
                .paper(cornerRadius: radius)
                .contentShape(.rect(cornerRadius: radius))
                .rowContainer(RoundedRectangle(cornerRadius: radius), padding: Self.inset)
                // 照高提给它时竖排把高平分给几块：要两行的那句只分到一行、截掉开头，卡底下空出一截
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: lead ? Spacing.group : Spacing.item) {
                BoardWaitAsk(ask: held.asks[0], named: held.asks.count > 1, size: !lead ? .regular : place.isColumn ? .column : .lead)
                if place != .held { others }
            }
            Spacer(minLength: !lead ? Spacing.glyph : place != .held && holdsMore ? Spacing.block : Self.air)
            BoardWaitFoot(held: held, project: project)
        }
        .padding(.horizontal, Self.inset).padding(.top, lead ? Self.crown : Spacing.group).padding(.bottom, lead ? Self.inset : Spacing.group)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var holdsMore: Bool { held.asks.count > 1 || !held.running.isEmpty }

    @ViewBuilder private var others: some View {
        ForEach(held.asks.dropFirst()) { ask in
            BoardRule()
            BoardLink(to: ask.session, role: .part) { BoardWaitAsk(ask: ask, named: true, size: .regular) }
        }
        ForEach(held.running, id: \.state.sessionID) { agent in
            BoardLink(to: agent.state, role: .part) { BoardWaitAside(agent: agent) }
        }
    }

    private static let inset = Spacing.block
    #if os(iOS)
    private static let crown: CGFloat = 20
    /// 那一句与底下那一行之间空多少：光在这一截里化开
    private static let air: CGFloat = 44
    #else
    private static let crown = Spacing.block
    private static let air: CGFloat = 28
    #endif
}

/// 在问你的一步问的那一句；出了事、没有话的，状态字就是那一句。一件里几步都在问时，底下写是哪一步（`named`）。
private struct BoardWaitAsk: View {
    enum Size { case regular, column, lead }

    let ask: TaskBoard.Held.Ask
    let named: Bool
    let size: Size
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.hair) {
            switch size {
            case .regular: line(Typography.bodyStrong, lines: 2)
            case .column: tight(TaskMetrics.ask, lines: 5)
            // 高是给定的（Cue 举着的那张）时，放不下就退一档
            case .lead: ViewThatFits(in: .vertical) { tight(Typography.ask, lines: 3); tight(Typography.title, lines: 3); line(Typography.bodyStrong, lines: 2) }
            }
            if named, let step = ask.agent.name(at: workspace.services.speech).step {
                Text(verbatim: step).font(TaskMetrics.head).foregroundStyle(palette.ink2).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    /// 圆体自己的行高给大字松了：几行散开，读不成一句
    private func tight(_ font: Font, lines: Int) -> some View { line(font, lines: lines).lineHeight(.multiple(factor: 1.3)) }

    /// 截的是末行的开头：要你定什么多半在句尾
    private func line(_ font: Font, lines: Int) -> some View {
        let shown = workspace.shown(ask.agent), asked = ask.session.awaited?.line
        return Text(wholeWords: asked ?? shown.label).font(font)
            .lineLimit(lines).truncationMode(.head).multilineTextAlignment(.leading)
            .foregroundStyle(asked == nil ? shown.labelTint(palette) : palette.ink)
    }
}

/// 这件任务别的步骤还在跑：一行小字，写哪一步；没有自己的步骤名时写它做到哪了，不把任务名再写一遍。
private struct BoardWaitAside: View {
    let agent: SessionListItem
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        let pulse = workspace.pulse(of: agent), step = agent.name(at: workspace.services.speech).step
        HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
            if let shown = pulse.shown { StateDot(shown: shown) }
            Text(verbatim: step ?? SessionProgress.said(of: agent.state) ?? pulse.shown?.label ?? "").foregroundStyle(palette.ink2)
        }
        .font(TaskMetrics.head)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    static func step(of agent: SessionListItem, at moment: Speech.Moment) -> String {
        let name = agent.name(at: moment)
        return name.step ?? name.title
    }
}

/// 它的 Mac 没开、话发不过去：等你的卡上、会话行里写在等了多久前面的一个记号。哪一台、什么时候能发写在"几件等你"旁边与回复框上。
struct MacOffMark: View {
    let session: SessionState
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette

    var body: some View {
        if let off = MacUnreachable(session, at: services.speech) {
            Image(.mac).font(Glyph.small).foregroundStyle(palette.ink3).iconLabel(off.title).transition(.opacity)
        }
    }
}

/// 坐在光上的一行：哪件任务（前面是它的项目），行尾等了多久。一行放不下时（iPad 的窄列、辅助字号）名字独占一行。
private struct BoardWaitFoot: View {
    let held: TaskBoard.Held
    let project: Project?
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                name
                Spacer(minLength: Spacing.item)
                clock
            }
            VStack(alignment: .leading, spacing: 0) { name; clock }
        }
        .font(TaskMetrics.head).foregroundStyle(palette.ink2).lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var name: some View {
        let name = held.agent.name(at: workspace.services.speech)
        return HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
            if held.item.task.isPinned { BoardPin() }
            // 不用项目自己的颜色：橙图标在橙光上、蓝图标在绿光上都发脏
            if let project { Image(ProjectGlyph.icon(project)).font(Glyph.project(TaskMetrics.cardGlyph)) }
            Text(verbatim: Dotted(name.title.textGlyphs, held.asks.count > 1 ? nil : name.step).visible)
        }
    }

    private var clock: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.glyph) {
            MacOffMark(session: held.session)
            if answered { Text("回答已写好") } else { LiveText(style: SessionClock.waiting(since: held.session.stateSince).live(.span)) }
        }
        .fixedSize()
    }

    /// 它的 Mac 没开，回答先写好了，醒了就去发
    private var answered: Bool {
        guard let question = held.session.answerableQuestion, MacUnreachable(held.session, at: workspace.services.speech) != nil else { return false }
        return workspace.services.settings.draftAnswer(for: held.session.id).answers(question)
    }
}
