#if os(macOS)
import CueStore
import Foundation
import OSLog

/// 起的是用户机器上未改动的官方 `agy acp`，全走 ACP 标准：不定义 Agent、不碰它的凭证与库。
/// 指引（`SessionBrief`）经 `session/new` 的 `_meta.antigravity.systemPrompt.append` 追加在它的系统提示之后（握手报 `_meta.antigravity.systemPrompt.append`；
/// 标准的 `systemPrompt` 字段它不认，1.5.22 实测）：接着的会话（`session/load`）不带，与 Grok 一样，在终端开、在 CuePad 接着的会话没有它。
/// 它报的模型配置项是一个模型配上思考档（`thought_level`），另报的 `models` 是按档拆开的旧式清单，不用。
///
/// 会话不落进可读的文件，历史由这里经 ACP 记进库（与 OpenCode 一样，`AgentFacts.sessionFiles` 为 nil，接入时才起）：
/// - 接入时与重新检查时（`recheck()`，上一遍还在跑就不再起）起一个 `agy acp` 列出全部会话（`session/list`，1.5.22 实测这一步要联网，所以不在每次回到前台时列）：列表报的最后活动时刻与库里的不同的才重读，近期的经 `session/load` 读回放成对话，
///   更早的只记名字与时刻，点开时再读（`restoreTranscript(of:)`）；列表里没有了的从库里删掉；什么都没变的一趟不写库。在 CuePad 里开着的会话不重读（同一会话两个进程同开会出事）。
/// - 托管着的会话，它的进程报什么记什么（`AgyHistory`）：接着时的回放加之后的实况。
@MainActor
public final class AgyRuntime: AgentRuntime {
    static let log = Logger(subsystem: AppIdentity.id, category: "agy")

    let bridge: Bridge
    private let paths: AgentPaths
    let store: CueStore
    let hostID: String
    private let agy: @Sendable () async -> URL?
    private let locate: @Sendable () async -> ExecutableLocator
    private let transcriptWindow: TimeInterval
    private var host: ACPHost!
    private var live: [String: AgyHistory] = [:]
    private var replaying: [String: Date] = [:]
    private var backfill: Task<Void, Never>?
    private var indexing = false

    public init(
        bridge: Bridge, paths: AgentPaths, store: CueStore, hostID: String, brief: SessionBrief, agy: @escaping @Sendable () async -> URL?,
        locate: @escaping @Sendable () async -> ExecutableLocator = { await .system }, transcriptWindow: TimeInterval, timing: Timing = .system
    ) {
        self.bridge = bridge
        self.paths = paths
        self.store = store
        self.hostID = hostID
        self.agy = agy
        self.locate = locate
        self.transcriptWindow = transcriptWindow
        host = ACPHost(.agy, bridge: bridge, brief: brief, timing: timing, launching: { [weak self] _ in
            guard let self else { throw AgentRuntimeError.notInstalled(.agy) }
            let (executable, arguments, environment) = try await self.launchable(AgyDialect.arguments)
            return ACPHost.Launching(
                executable: executable, environment: environment, dialect: AgyDialect(arguments: arguments),
                meta: ["antigravity": ["systemPrompt": ["append": .string(brief.text)]]])
        }, sessionFile: { _, _, _ in nil }, record: { [weak self] in self?.recorded($0, $1) }, exited: { [weak self] in self?.exited($0) })
    }

    public func start() throws {
        host.start()
        reindex()
    }

    public func stop() -> @concurrent @Sendable () async -> Void {
        backfill?.cancel()
        backfill = nil
        indexing = false
        return host.stop()
    }

    public func recheck() {
        if backfill != nil { reindex() }
    }

    private func reindex() {
        guard !indexing else { return }
        indexing = true
        backfill = Task { [weak self] in
            await self?.index()
            self?.indexing = false
        }
    }

    public func open(
        in directory: URL, launchToken: String, name: String?, model: ModelKey?, thinking: ThinkingLevel?
    ) async throws -> Session.ID {
        let id = try await host.open(in: directory, launchToken: launchToken)
        // agy 的 ACP 没有改名（1.5.22），标题由它按内容自己起；带着名字去配置会失败、连会话一起收掉
        return try await configure(opened: id, name: nil, model: model, thinking: thinking, on: bridge)
    }

    public func released(_ sessionID: String, last: SessionProcess?) async { await host.released(sessionID, last: last) }

    public func resume(_ session: IndexedSession) async throws -> Session.ID {
        if bridge.session(sessionID: session.id) == nil {
            live[session.id] = AgyHistory(sessionID: session.id, cwd: session.cwd, files: store.files)
            replaying[session.id] = session.lastActivityAt
        }
        do {
            let id = try await host.resume(session)
            if let at = replaying.removeValue(forKey: session.id) {
                try live[session.id]?.replayed(at: at)
                await save(session.id)
            }
            return id
        } catch {
            replaying[session.id] = nil
            live[session.id] = nil
            throw error
        }
    }

    /// 托管着的，手上就是整段：同一会话不另起进程读。另起进程读的工夫里在 CuePad 接着用了，读出来的已经旧了，也写手上这份
    public func restoreTranscript(of session: IndexedSession) async throws {
        if live[session.id] == nil {
            let read = try await reread(session, files: store.files)
            if live[session.id] == nil { return try await store.restoreTranscript(read.whole) }
        }
        await save(session.id)
    }

    public func stepDetail(_ calls: [String], of session: IndexedSession) async throws -> ToolCallDetail {
        let lines = if let live = live[session.id] { live.toolLines } else { try await reread(session, files: nil).toolLines }
        return ToolCallDetail.read(lines, calls: calls)
    }

    static func path(_ sessionID: String) -> String { "agy:\(sessionID)" }

    func launchable(_ arguments: [String]) async throws -> (URL, [String], [String: String]) {
        guard let executable = await agy() else { throw AgentRuntimeError.notInstalled(.agy) }
        return (executable, paths.launchArguments(of: .agy, arguments), await locate().environment(launching: executable, overrides: paths.launchEnvironment(of: .agy)))
    }

    /// 托管着的会话报的一样：接着时的回放按列表的时刻记，之后的按到达的此刻
    private func recorded(_ sessionID: String, _ record: ACPRecord) {
        if live[sessionID] == nil, let cwd = bridge.session(sessionID: sessionID)?.cwd.path {
            live[sessionID] = AgyHistory(sessionID: sessionID, cwd: cwd, files: store.files)
        }
        do {
            try live[sessionID]?.ingest(record, at: replaying[sessionID] ?? .now)
        } catch {
            Self.log.error("记 Antigravity 会话 \(sessionID, privacy: .public) 的对话失败：\(String(describing: error), privacy: .public)")
        }
        switch record {
        case .said, .ended: Task { await save(sessionID) }
        case .update(let update) where update["sessionUpdate"]?.string == "session_info_update": Task { await save(sessionID) }
        case .update: break
        }
    }

    /// 进程没了，它报的到此为止：之后会话可能在终端里接着，步骤明细照没开着的那样重读。这时已经又接上了的不动。
    private func exited(_ sessionID: String) {
        if replaying[sessionID] == nil, bridge.session(sessionID: sessionID) == nil { live[sessionID] = nil }
    }

    private func save(_ sessionID: String) async {
        guard replaying[sessionID] == nil, let history = live[sessionID], history.round > 0 else { return }
        do {
            _ = try await store.upsertSessions([upsert(history, at: history.checkpoint.lastActivity ?? .now)], host: hostID)
        } catch {
            Self.log.error("写 Antigravity 会话 \(sessionID, privacy: .public) 的对话失败：\(String(describing: error), privacy: .public)")
        }
    }

    private func upsert(_ history: AgyHistory, at: Date) -> SessionUpsert {
        let info = history.history
        let indexed = IndexedSession(
            id: info.sessionID ?? "", path: Self.path(info.sessionID ?? ""), cwd: info.cwd ?? "", title: info.displayName, lastActivityAt: at, agent: .agy)
        return SessionUpsert(session: indexed, checkpoint: nil, transcript: history.whole, whole: true)
    }

    private func index() async {
        do {
            try await withAgy { [self] connection in
                let listed = try await list(on: connection)
                let stored = Dictionary(
                    try await store.indexedSessions().filter { $0.agent == .agy }.map { ($0.id, $0.lastActivityAt) }, uniquingKeysWith: { first, _ in first })
                let recent = Date.now.addingTimeInterval(-transcriptWindow)
                var wrote = false
                for (session, title) in listed {
                    try Task.checkCancellation()
                    let known = stored[session.id]
                    if let known, abs(known.timeIntervalSince(session.lastActivityAt)) < 0.001 { continue }
                    guard bridge.session(sessionID: session.id) == nil else { continue }
                    wrote = true
                    let upsert = if session.lastActivityAt > recent {
                        upsert(try await replay(session, title: title, files: store.files, on: connection), at: session.lastActivityAt)
                    } else {
                        SessionUpsert(session: session, checkpoint: nil, transcript: nil)
                    }
                    // 列出之后在 CuePad 里又用过：那边写的（`save`）更新
                    guard try await store.indexedSession(session.id)?.lastActivityAt == known else { continue }
                    _ = try await store.upsertSessions([upsert], host: hostID)
                }
                // 托管着的也留：列的工夫里新开的，列表里还没有它
                let kept = Set(listed.map(\.session.id)).union(live.keys)
                if wrote || !kept.isSuperset(of: stored.keys) { try await store.retainSessions(paths: Set(kept.map(Self.path)), agent: .agy, host: hostID) }
            }
        } catch is CancellationError {
        } catch {
            Self.log.error("Antigravity 会话索引失败：\(String(describing: error), privacy: .public)")
        }
    }

    private func list(on connection: ACPConnection) async throws -> [(session: IndexedSession, title: String?)] {
        var sessions: [(session: IndexedSession, title: String?)] = [], cursor: String?
        repeat {
            let page = try await connection.call("session/list", cursor.map { ["cursor": .string($0)] } ?? [:])
            sessions += (page["sessions"]?.array ?? []).compactMap { info in
                guard let id = info["sessionId"]?.string, let cwd = info["cwd"]?.string,
                      let updated = info["updatedAt"]?.string.flatMap(Self.date) else { return nil }
                let title = info["title"]?.string
                let shown = SessionName.display(name: title, firstMessage: nil)
                return (IndexedSession(id: id, path: Self.path(id), cwd: cwd, title: shown, lastActivityAt: updated, agent: .agy), title)
            }
            cursor = page["nextCursor"]?.string
        } while cursor != nil
        return sessions
    }

    private func reread(_ session: IndexedSession, files: AttachmentFiles?) async throws -> AgyHistory {
        try await withAgy { [self] in try await replay(session, title: nil, files: files, on: $0) }
    }

    /// 回放先于 `session/load` 的回应到；会话名（`session_info_update`）在回应之后才报，用列表里的（`title`）
    private func replay(_ session: IndexedSession, title: String?, files: AttachmentFiles?, on connection: ACPConnection) async throws -> AgyHistory {
        var updates: [JSONValue] = []
        connection.onNotification = { method, params in
            if method == "session/update", params["sessionId"]?.string == session.id, let update = params["update"] { updates.append(update) }
        }
        defer { connection.onNotification = nil }
        try await connection.call("session/load", ["sessionId": .string(session.id), "cwd": .string(session.cwd), "mcpServers": []])
        var history = AgyHistory(sessionID: session.id, cwd: session.cwd, files: files)
        history.named(title)
        for update in updates { try history.ingest(.update(update), at: session.lastActivityAt) }
        try history.replayed(at: session.lastActivityAt)
        return history
    }

    private func withAgy<T>(_ body: (ACPConnection) async throws -> T) async throws -> T {
        let (executable, arguments, environment) = try await launchable(AgyDialect.arguments)
        let connection = try await ACPConnection.launch(executable, arguments, environment: environment)
        return try await withStopped(connection, stop: { await $0.shutdown() }, body)
    }
}

struct AgyDialect: ACPDialect {
    static let arguments = ["acp"]

    var agent: AgentKind { .agy }
    var arguments: [String] = Self.arguments
    var account: ModelAccount? { AgyRuntime.account }

    /// 只能当问一句就走的小会话：说明追加在它的系统提示后面，不换它的身份；来问权限的一律不给（`ACPSession`）。
    /// 会话它一定会存，所以给一个用完就删的目录，不进用户的历史；登录在系统钥匙串里，照用。
    func brain(_ config: CueBrainConfig, directory: URL) throws -> ACPBrainSetup {
        guard config.mcp.isEmpty else { throw HostedSessionError.rejected(String(localized: "Antigravity 不能当 Cue")) }
        let home = directory.appending(path: "gemini", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return ACPBrainSetup(
            arguments: ["\(AgyRuntime.facts.homeOption!)=\(home.path)"] + Self.arguments, environment: [:],
            meta: ["antigravity": ["systemPrompt": ["append": .string(config.systemPrompt)]]])
    }
}
#endif
