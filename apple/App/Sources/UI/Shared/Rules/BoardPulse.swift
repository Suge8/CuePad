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

    /// 要他看一眼：没了动静，或没送达、出错、被打断。看板上排在前面，窄的一行把时间让给这几个字。
    @MainActor var stands: Bool { shown?.quietSince != nil || shown?.speaksOnTask == true }

    /// 上下文用掉几成；还宽松时不写
    var meter: ContextMeter? { session?.context.flatMap(ContextMeter.init).flatMap { $0.level == .roomy ? nil : $0 } }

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
        let shown = shown(live)
        return BoardPulse(shown: shown, session: live.state, handoff: handoff(of: live.state, shown: shown))
    }

    struct BoardGroup: Identifiable {
        let id: UUID
        let work: [TaskBoard.Work]
    }

    /// 看板上在跑的按项目收拢。项目照会话条上的次序，里面最近开工的在前；置顶的、要他看一眼的（`BoardPulse.stands`）排在自己项目的前头，那个项目也排到前头。
    func grouped(_ works: [TaskBoard.Work]) -> [BoardGroup] {
        let projects = Dictionary(uniqueKeysWithValues: (catalog?.projects ?? []).enumerated().map { ($1.id, $0) })
        let ranked = works.map { work in
            let pulse = pulse(of: work.agent)
            return (work: work, rank: work.item.task.isPinned ? 0 : pulse.stands || work.agents.dropFirst().contains { self.pulse(of: $0).stands } ? 1 : 2,
                    began: pulse.session?.busySince ?? work.item.task.startedAt ?? .distantPast)
        }
        return Dictionary(grouping: ranked, by: \.work.project).sorted {
            ($0.value.map(\.rank).min()!, projects[$0.key] ?? .max) < ($1.value.map(\.rank).min()!, projects[$1.key] ?? .max)
        }.map { project, works in
            BoardGroup(id: project, work: works.sorted { ($0.rank, $1.began, $0.work.item.id.uuidString) < ($1.rank, $0.began, $1.work.item.id.uuidString) }.map(\.work))
        }
    }
}
