#if os(macOS)
import AppKit
import CueBridge
import CueStore
import Foundation
import SystemConfiguration

@MainActor
final class MacAgentsRecorder {
    private let store: CueStore
    private let host: String
    private let agents: AgentIntegrations
    private let runtimes: [AgentKind: any AgentRuntime]
    /// 正在测的那一遍。`only`：只再问这一家的（`refresh`），nil 是每家都测。
    private var latest: (round: Task<MacAgents, any Error>, only: AgentKind?)?
    private var testing: Task<MacAgents, any Error>? { latest.flatMap { $0.only == nil ? $0.round : nil } }

    init(store: CueStore, host: String, agents: AgentIntegrations, runtimes: [AgentKind: any AgentRuntime]) {
        self.store = store
        self.host = host
        self.agents = agents
        self.runtimes = runtimes
    }

    /// 不要求重新检测时，正在测的那一遍就是最新的，等它。
    @discardableResult
    func record(redetecting: Bool = false) async throws -> MacAgents {
        if !redetecting, let testing { return try await testing.value }
        if redetecting { for runtime in runtimes.values { runtime.recheck() } }
        return try await round { [agents] in
            await agents.test(redetecting: redetecting)
            return true
        }
    }

    /// 只再问这一家有哪些模型；正在测的那一遍里有它就是最新的，等它。
    func refresh(_ kind: AgentKind) async throws {
        if let latest, latest.only == nil || latest.only == kind {
            _ = try await latest.round.value
        } else {
            _ = try await round(only: kind) { [agents] in await agents.refresh(kind) }
        }
    }

    /// 一遍接一遍：`test` 交回问出了新的没有，有才记。
    private func round(only: AgentKind? = nil, _ test: @escaping @MainActor () async -> Bool) async throws -> MacAgents {
        let before = latest?.round
        let round = Task { [self] in
            _ = await before?.result
            guard await test() else { return try await store.macAgents(on: host) }
            let found = agents.found(on: host)
            let name = SCDynamicStoreCopyComputerName(nil, nil) as String?
            try await store.recordMacAgents(host: host, name: name, found.agents, problems: found.problems)
            return try await store.macAgents(on: host)
        }
        latest = (round, only)
        defer { if latest?.round == round { latest = nil } }
        return try await round.value
    }

    /// 正在测的那一遍测完、记下。
    func finish() async throws { _ = try await latest?.round.value }

    /// 正在测就等那一遍；测完了、有一家能当 Cue 的就够了，一家都没有才把用不了的再问一遍（一直不回话的要等到超时）。
    func readyBrain() async throws {
        if testing == nil, !agents.found(on: host).brains.isEmpty { return }
        try await record()
    }

    func keep(notifications center: NotificationCenter) async throws {
        let statuses = Observations { [agents] in agents.statuses }
        let wakes = center.notifications(named: NSWorkspace.didWakeNotification)
        try await withThrowingDiscardingTaskGroup { group in
            group.addTask {
                for await _ in wakes { try await self.record(redetecting: true) }
            }
            group.addTask {
                for await _ in statuses where await self.agents.detected {
                    while await self.agents.outdated { try await self.record() }
                }
            }
        }
    }
}
#endif
