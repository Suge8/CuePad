import CueStore
import Foundation

nonisolated enum TaskNext: Equatable, Sendable {
    case agent(SessionShown, session: SessionState)
    case start(leaf: Card)

    init?(shown: SessionShown?, session: SessionState?, startable leaf: Card?) {
        if let shown, let session, Self.wantsLook(shown) {
            self = .agent(shown, session: session)
        } else if let leaf, session == nil {
            self = .start(leaf: leaf)
        } else {
            return nil
        }
    }

    private static func wantsLook(_ shown: SessionShown) -> Bool {
        switch shown.status {
        case .delivery, .working, .asking, .awaitsReply, .cueAsking, .failed, .halted, .unread, .interrupted, .unknown: true
        case .idle, .resting, .fresh, .ended: false
        }
    }

    var speech: String {
        switch self {
        case .agent(let shown, _): shown.label
        case .start: String(localized: "可以开始")
        }
    }
}

extension Workspace {
    func next(for task: Card, in agents: AgentLinks, steps: TaskProgress?) -> TaskNext? {
        guard task.status != .done, task.archivedAt == nil else { return nil }
        let agent = agent(of: task.id, in: agents)
        let startable = steps == nil && !isLaunching(task.id, in: agents) ? task : nil
        return TaskNext(shown: agent?.shown, session: agent?.session, startable: startable)
    }

    func next(for item: TaskBoard.Item, shown: SessionShown?) -> TaskNext? {
        guard item.task.status != .done, item.task.archivedAt == nil else { return nil }
        return TaskNext(shown: shown, session: item.agent?.state, startable: item.reaching ? nil : item.leaf)
    }

    func agent(of task: UUID, in agents: AgentLinks) -> (shown: SessionShown, session: SessionState)? {
        #if os(macOS)
        guard let agent = agents.items[task].map(withHostedState) else { return nil }
        #else
        guard let agent = agents.items[task] else { return nil }
        #endif
        return (shown(agent), agent.state)
    }

    func lead(of steps: [Card], in agents: AgentLinks) -> TaskNext? {
        let nexts = steps.compactMap { next(for: $0, in: agents, steps: nil) }
        func needsYou(_ next: TaskNext) -> Bool { if case .agent(let shown, _) = next { shown.needsYou } else { false } }
        func agent(_ next: TaskNext) -> Bool { if case .agent = next { true } else { false } }
        return nexts.first(where: needsYou) ?? nexts.first(where: agent) ?? nexts.first
    }
}

extension TaskNext {
    var speaks: Bool { if case .agent(let shown, _) = self { shown.speaksOnTask } else { false } }
    var starts: Bool { if case .start = self { true } else { false } }
    var isRunning: Bool { if case .agent(let shown, _) = self { shown.isRunning } else { false } }
}

extension SessionShown {
    var speaksOnTask: Bool {
        if status == .unknown { return away == nil }
        return needsYou || status == .interrupted || status == .unread
    }
}
