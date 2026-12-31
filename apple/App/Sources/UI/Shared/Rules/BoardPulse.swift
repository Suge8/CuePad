import CueStore
import SwiftUI

nonisolated struct BoardPulse: Equatable {
    enum Tier: Int, CaseIterable, Comparable {
        case needsYou, running, resting

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    var shown: SessionShown?
    /// 谁在做；会话还没开出来时是要开的那家
    var agent: Open<AgentKind>?
    var session: SessionState?
    var handoff: CueHandoff?

    init(shown: SessionShown? = nil, session: SessionState? = nil, handoff: CueHandoff? = nil) {
        self.shown = shown
        self.session = session
        agent = session?.agent
        self.handoff = handoff
    }

    /// 有 Agent 接手、手上却没有它的会话：正在开的照那条请求写；会话那一行还没同步到的，写状态未确认。
    init(opening launch: DeliveryRequest?, at moment: Speech.Moment) {
        shown = launch.flatMap { SessionShown(opening: $0, at: moment) } ?? SessionShown(status: .unknown)
        agent = (launch?.launch?.agent).map(Open.known)
    }

    /// 上下文快满、又没有更要紧的状态要写。看板上只有这一条线：过了才亮读数、给压缩钮、排到要管的那一档
    @MainActor var fullContext: ContextMeter? {
        speaks ? nil : session?.notableContext.flatMap { $0.level == .critical ? $0 : nil }
    }

    /// 多久了。和项目名同排时，告警顶替它，项目名才写得下
    @MainActor func clock(beside project: Project?) -> SessionClock? { project != nil && fullContext != nil ? nil : shown?.clock }

    /// 卡底就地处理的那颗
    @MainActor var rescue: SessionRescue? {
        let needsYou = if case .halted(_, needsYou: true) = shown?.status { true } else { false }
        return session.flatMap { SessionRescue.of($0, needsYou: needsYou).first(where: \.onCard) } ?? (fullContext == nil ? nil : .compact)
    }

    @MainActor var word: SessionShown? { shown.flatMap { $0.speaksOnTask ? $0 : nil } }

    @MainActor var speaks: Bool { word != nil }

    var isRunning: Bool { shown?.isRunning ?? false }

    @MainActor private var needsYou: Bool { speaks || fullContext != nil }

    @MainActor var tier: Tier {
        if needsYou { return .needsYou }
        return isRunning ? .running : .resting
    }

    @MainActor var steadyTier: Tier {
        if needsYou { return .needsYou }
        guard let shown else { return .resting }
        if case .ended = shown.status { return .resting }
        return .running
    }

    @MainActor func tint(_ palette: Palette) -> Color {
        word?.labelTint(palette) ?? (isRunning ? palette.signature : palette.ink3)
    }
}

extension Workspace {
    func pulse(of agent: SessionListItem?) -> BoardPulse {
        guard let agent else { return BoardPulse() }
        #if os(macOS)
        let live = withHostedState(agent)
        #else
        let live = agent
        #endif
        return derivedPulse(live)
    }

    func derivedPulse(_ live: SessionListItem) -> BoardPulse {
        let shown = shown(live)
        return BoardPulse(shown: shown, session: live.state, handoff: handoff(of: live.state, shown: shown))
    }

    func byAttention(_ work: [TaskBoard.Work]) -> [BoardPulse.Attention] { BoardPulse.byAttention(work) { shownPulse(of: $0.item) } }
}

extension BoardPulse {
    typealias Attention = (pinned: Bool, tier: Tier, work: [TaskBoard.Work])

    @MainActor static func byAttention(_ work: [TaskBoard.Work], pulse: (TaskBoard.Work) -> BoardPulse) -> [Attention] {
        let tiered = work.map { (work: $0, tier: pulse($0).steadyTier) }
        return [true, false].flatMap { pinned -> [Attention] in
            let tiers = Dictionary(grouping: tiered.filter { $0.work.item.task.isPinned == pinned }, by: \.tier)
            return Tier.allCases.compactMap { tier in tiers[tier].map { (pinned, tier, $0.map(\.work)) } }
        }
    }
}
