#if os(macOS)
import CueStore
import Foundation

@MainActor
final class ACPHost {
    struct Launching {
        var executable: URL
        var environment: [String: String]
        var dialect: any ACPDialect
        var meta: JSONValue?
    }

    private let agent: AgentKind
    private let bridge: Bridge
    private let brief: SessionBrief
    private let timing: Timing
    private let launching: (_ model: String?) async throws -> Launching
    private let sessionFile: (_ cwd: URL, _ sessionID: String, _ opened: JSONValue) -> URL?
    private let record: ((_ sessionID: String, ACPRecord) -> Void)?
    private let exited: ((_ sessionID: String) -> Void)?
    private let processes: HostedProcesses

    init(
        _ agent: AgentKind, bridge: Bridge, brief: SessionBrief, timing: Timing, launching: @escaping (_ model: String?) async throws -> Launching,
        sessionFile: @escaping (_ cwd: URL, _ sessionID: String, _ opened: JSONValue) -> URL?, record: ((_ sessionID: String, ACPRecord) -> Void)? = nil,
        exited: ((_ sessionID: String) -> Void)? = nil
    ) {
        self.agent = agent
        self.bridge = bridge
        self.brief = brief
        self.timing = timing
        self.launching = launching
        self.sessionFile = sessionFile
        self.record = record
        self.exited = exited
        processes = HostedProcesses(bridge: bridge, timing: timing)
    }

    func open(in directory: URL, launchToken: String, model: String? = nil) async throws -> Session.ID {
        try await host(in: directory, model: model, launchToken: launchToken, sessionID: nil, admission: try processes.admission()) {
            try await $0.open(in: directory, meta: $1.meta)
        }
    }

    func released(_ sessionID: String, last: SessionProcess?) async { await processes.vacate(sessionID, last: last) }

    func resume(_ session: IndexedSession, admit: @escaping @MainActor () throws -> Void = {}) async throws -> Session.ID {
        if let live = bridge.session(sessionID: session.id) { return live.id }
        let directory = URL(filePath: session.cwd, directoryHint: .isDirectory)
        return try await processes.resume(session.id) { [self] admission in
            try admit()
            return try await host(in: directory, model: nil, launchToken: nil, sessionID: session.id, admission: admission) { acp, _ in
                try await acp.load(session.id, in: directory)
            }
        }
    }

    func start() {
        processes.start()
    }

    func stop() -> @concurrent @Sendable () async -> Void {
        processes.stop()
    }

    private func host(
        in directory: URL, model: String?, launchToken: String?, sessionID known: String?, admission: HostedProcesses.Admission,
        open: @escaping @MainActor (ACPSession, Launching) async throws -> String
    ) async throws -> Session.ID {
        let launch = try await launching(model)
        let session = ACPSession(dialect: launch.dialect, bridge: bridge, brief: brief, processes: processes)
        session.onRecord = record
        let connection: ACPConnection, sessionID: String
        do {
            (connection, sessionID) = try await withDeadline(AgentTimeouts.launch, timing: timing, orThrow: AgentRuntimeError.launchTimedOut(agent)) {
                let connection = try await session.launch(launch.executable, environment: launch.environment, directory: directory) {
                    [processes = self.processes] process in try await processes.admit(process, for: known, admission)
                }
                return (connection, try await open(session, launch))
            }
        } catch {
            await session.connection?.shutdown()
            throw error
        }
        let process = connection.process
        guard !connection.isClosed else {
            throw AgentRuntimeError.launchFailed(agent, await process.exited()?.text ?? String(localized: "会话打开后立即退出"))
        }
        var state = Session(
            id: Session.bridgeID(sessionID: sessionID, pid: process.pid), sessionID: sessionID, agent: agent, sessionFile: sessionFile(directory, sessionID, session.opened), pid: process.pid,
            cwd: directory, state: .settled, stateSince: .now)
        state.launchToken = launchToken
        processes.adopt(process, as: sessionID)
        if let exited {
            Task {
                _ = await process.waitForExit()
                exited(sessionID)
            }
        }
        session.attach(state)
        return state.id
    }
}
#endif
