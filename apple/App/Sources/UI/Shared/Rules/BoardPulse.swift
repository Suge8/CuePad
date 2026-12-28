import CueStore
import SwiftUI

nonisolated struct BoardPulse: Equatable {
    enum Tier: Int, CaseIterable, Comparable {
        case needsYou, running, resting

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    enum Word: Equatable {
        case state(SessionShown)
        case context(ContextMeter)
    }

    var shown: SessionShown?
    var session: SessionState?
    var handoff: CueHandoff?

    init(shown: SessionShown? = nil, session: SessionState? = nil, handoff: CueHandoff? = nil) {
        self.shown = shown
        self.session = session
        self.handoff = handoff
    }

    var fullContext: ContextMeter? {
        session?.context.flatMap(ContextMeter.init).flatMap { $0.level == .critical ? $0 : nil }
    }

    @MainActor var word: Word? {
        if let shown, shown.speaksOnTask { return .state(shown) }
        return fullContext.map(Word.context)
    }

    @MainActor var speaks: Bool { word != nil }

    var isRunning: Bool { shown?.isRunning ?? false }

    @MainActor var tier: Tier {
        if speaks { return .needsYou }
        return isRunning ? .running : .resting
    }

    @MainActor var steadyTier: Tier {
        if speaks { return .needsYou }
        guard let shown else { return .resting }
        if case .ended = shown.status { return .resting }
        return .running
    }

    @MainActor func tint(_ palette: Palette) -> Color {
        switch word {
        case .state(let shown): shown.labelTint(palette)
        case .context: palette.failure
        case nil: isRunning ? palette.signature : palette.ink3
        }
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

    func byAttention(_ work: [TaskBoard.Work]) -> [BoardPulse.Attention] { BoardPulse.byAttention(work, pulse: shownPulse(of:)) }
}

extension BoardPulse {
    typealias Attention = (pinned: Bool, tier: Tier, work: [TaskBoard.Work])

    @MainActor static func byAttention(_ work: [TaskBoard.Work], pulse: (SessionListItem?) -> BoardPulse) -> [Attention] {
        let tiered = work.map { (work: $0, tier: pulse($0.agent).steadyTier) }
        return [true, false].flatMap { pinned -> [Attention] in
            let tiers = Dictionary(grouping: tiered.filter { $0.work.item.task.isPinned == pinned }, by: \.tier)
            return Tier.allCases.compactMap { tier in tiers[tier].map { (pinned, tier, $0.map(\.work)) } }
        }
    }
}
