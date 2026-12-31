#if os(macOS)
import CueStore
import Foundation

@MainActor
public final class ClaudeCodeRuntime: AgentRuntime {
    let bridge: Bridge
    let paths: AgentPaths
    private let brief: SessionBrief
    let claude: @Sendable () async -> URL?
    let locate: @Sendable () async -> ExecutableLocator
    private let store: CueStore
    private let hosted: HostedProcesses
    private let timing: Timing

    public init(
        bridge: Bridge, paths: AgentPaths, store: CueStore, brief: SessionBrief, claude: @escaping @Sendable () async -> URL?,
        locate: @escaping @Sendable () async -> ExecutableLocator = { await .system }, timing: Timing = .system
    ) {
        self.timing = timing
        self.claude = claude
        self.bridge = bridge
        hosted = HostedProcesses(bridge: bridge, timing: timing)
        self.paths = paths
        self.brief = brief
        self.locate = locate
        self.store = store
    }

    private func checkpoint(of sessionID: String) async -> HistoryCheckpoint? {
        guard let data = try? await store.checkpoint(of: sessionID) else { return nil }
        return try? JSONDecoder().decode(HistoryCheckpoint.self, from: data)
    }

    private func remembered(_ sessionID: String) async -> (name: String?, firstMessage: String?)? {
        await checkpoint(of: sessionID).map { ($0.name, $0.firstMessage) }
    }

    private var home: URL { paths.home(of: .claudeCode) }

    public func start() throws { hosted.start() }

    public func stop() -> @concurrent @Sendable () async -> Void { hosted.stop() }

    public func open(
        in directory: URL, launchToken: String, name: String?, model: ModelKey?, thinking: ThinkingLevel?
    ) async throws -> Session.ID {
        let sessionID = UUID().uuidString.lowercased()
        let id = try await launch(
            sessionID: sessionID, arguments: ["--session-id", sessionID], in: directory, launchToken: launchToken, admission: try hosted.admission())
        return try await configure(opened: id, name: name, model: model, thinking: thinking, on: bridge)
    }

    public func resume(_ session: IndexedSession) async throws -> Session.ID {
        if let live = bridge.sessions.first(where: { $0.agent == .claudeCode && $0.sessionID == session.id }) { return live.id }
        return try await hosted.resume(session.id) { [self] admission in
            // 终端里开着它时两个进程会同写一个会话文件：问 Claude Code 自己
            if try await running().contains(where: { $0.sessionID == session.id }) { throw AgentRuntimeError.openElsewhere }
            let directory = URL(filePath: session.cwd, directoryHint: .isDirectory)
            // Claude Code 接着会话时用配置里的模型，不记得这个会话里换过的：带上 CuePad 记下的
            let model = try? await store.lastModel(ofSession: session.id)
            return try await launch(
                sessionID: session.id, arguments: Self.resumeArguments(session.id, session.path) + (model.map { ["--model", $0.id] } ?? []), model: model,
                in: directory, launchToken: nil, known: await remembered(session.id), admission: admission)
        }
    }

    public func released(_ sessionID: String, last: SessionProcess?) async { await hosted.vacate(sessionID, last: last) }

    private func executable() async throws -> (url: URL, environment: [String: String]) {
        guard let claude = await claude() else { throw AgentRuntimeError.notInstalled(.claudeCode) }
        let locator = await locate()
        return (claude, locator.environment(launching: claude, overrides: paths.launchEnvironment(of: .claudeCode)))
    }

    private func launch(
        sessionID: String, arguments: [String], model: ModelKey? = nil, in directory: URL, launchToken: String?,
        known: (name: String?, firstMessage: String?)? = nil, admission: HostedProcesses.Admission
    ) async throws -> Session.ID {
        let claude = try await executable()
        let session = ClaudeHostedSession(bridge: bridge, processes: hosted, timing: timing)
        let allowed = brief.claudeRules(writable: SessionBrief.writable(in: directory))
        let process = try await session.host(
            executable: claude.url,
            arguments: arguments + ["--add-dir", store.files.directory.path(percentEncoded: false), "--append-system-prompt", brief.text]
                + (allowed.isEmpty ? [] : ["--allowedTools", allowed.joined(separator: ",")]),
            directory: directory,
            environment: claude.environment)
        try await hosted.admit(process, for: sessionID, admission)
        let cwd = URL(filePath: ClaudeCode.realPath(directory), directoryHint: .isDirectory)
        do {
            return try await session.connect(
                sessionID: sessionID, cwd: cwd, sessionFile: ClaudeCode.sessionFile(home: home, cwd: cwd, sessionID: sessionID), model: model, launchToken: launchToken,
                known: known).id
        } catch BridgeError.sessionEnded {
            let reason = await process.exited()
            throw ClaudeCodeError.exited(reason)
        } catch {
            await process.stop()
            if error as? BridgeError == .ackTimeout { throw AgentRuntimeError.launchTimedOut(.claudeCode) }
            throw error
        }
    }

    private struct Running: Decodable {
        var sessionID: String
        enum CodingKeys: String, CodingKey { case sessionID = "sessionId" }
    }

    private func running() async throws -> [Running] {
        let claude = try await executable()
        guard let result = await ChildProcess.run(claude.url, ["agents", "--json"], environment: claude.environment, timeout: AgentTimeouts.list, timing: timing),
              result.status == 0 else {
            throw ClaudeCodeError.listingFailed
        }
        return try JSONDecoder().decode([Running].self, from: Data(result.output.utf8))
    }
}

public enum ClaudeCodeError: Error, Equatable, ShownError {
    case exited(ShownText?)
    case listingFailed

    public var shown: String.LocalizationValue {
        switch self {
        case .exited(let reason): reason.map { "Claude Code 在后台退出：\($0.embedded)" } ?? "Claude Code 启动失败：未连接就退出了"
        case .listingFailed: "无法读取 Claude Code 当前打开的会话"
        }
    }
}
#endif
