#if os(macOS)
import CueStore
import Foundation
import Observation

@MainActor @Observable
public final class Bridge {
    @MainActor @Observable
    public final class Slot: Identifiable {
        public nonisolated let id: Session.ID
        public nonisolated let sessionID: String
        public nonisolated let cwd: URL
        public internal(set) var session: Session
        public var draft: LiveDraft? { feed.latest }
        public var saying: LiveDraft.Mark? { feed.saying }
        public var speaking: Bool { feed.speaking }
        /// 做到一半进程没了（崩溃、被杀）：槽位留着，已经流出来、还没落进会话文件的那段（`draft`）给对话照原样摆着，
        /// 这个会话再接上时换掉。只在这台 Mac 上、只到 CuePad 退出：说着的那段本来就只在桥上
        public internal(set) var cutOff = false
        private let feed = LiveDraftFeed()

        init(_ session: Session) {
            id = session.id
            sessionID = session.sessionID
            cwd = session.cwd
            self.session = session
        }

        func offer(_ next: LiveDraft?) { feed.offer(next) }
        func turn(running: Bool) { if running { feed.turnStarted() } else { feed.turnStopped() } }
    }

    /// 接着的会话，连同进程没了、留着那段话的（`Slot.cutOff`）
    var kept: [Slot] = []

    public var slots: [Slot] { kept.filter { !$0.cutOff } }

    public func cutOff(sessionID: String) -> Slot? { kept.first { $0.cutOff && $0.sessionID == sessionID } }

    public var sessions: [Session] { slots.map(\.session) }

    public func session(sessionID: String) -> Session? { slot(sessionID: sessionID)?.session }

    /// 醒着的：他睡着时选的设置还没换上的不算（`wake`）
    public func awake(sessionID: String) -> Session? { session(sessionID: sessionID).flatMap { $0.waking ? nil : $0 } }

    public func slot(sessionID: String) -> Slot? { slots.first { $0.sessionID == sessionID } }

    func began(_ delivery: UUID) { started.insert(delivery) }

    public func session(id: Session.ID) -> Session? { slots.first { $0.id == id }?.session }

    /// Agent 说已经开跑的几句（投送编号）。Claude Code 开跑约 100 毫秒后才写进会话记录，这段里被强杀，只有这里知道它可能已经动手了
    @ObservationIgnored public private(set) var started: Set<UUID> = []
    @ObservationIgnored private let connections: PiConnections
    @ObservationIgnored let hostedIdle: Duration
    @ObservationIgnored let timing: Timing
    @ObservationIgnored let paths: AgentPaths?
    @ObservationIgnored var controls: [Session.ID: any SessionLink] = [:]
    /// 资料库里这个会话的那一行：接上它时从那里接着（`attach`）
    @ObservationIgnored public var recorded: (_ sessionID: String) -> SessionState? = { _ in nil }
    @ObservationIgnored var idleTimers: [Session.ID: Task<Void, Never>] = [:]
    /// 已经请它退出的托管会话：同一个只请一次（Pi 收尾中再收到一次 SIGTERM 会跳过收尾直接退出）
    @ObservationIgnored var releasing: Set<Session.ID> = []
    /// 他睡着时选的设置还没换上的会话（`CueStore.wakeConfig`）：进程不管怎么来的，换上之前都不算醒（`wake`）
    @ObservationIgnored var waking: Set<String> = []
    @ObservationIgnored let turns = SessionGate()
    @ObservationIgnored private var subscribers: [UUID: (waking: Bool, sink: AsyncStream<SessionChange>.Continuation)] = [:]

    /// `brief`：连上 Pi 的会话就交给它（Pi 的进程不随 CuePad 退出，起进程时给的会过时）；别家由各自的 `AgentRuntime` 在开、接会话时交。
    public init(
        socketDirectory: URL = PiPaths().socketDirectory, paths: AgentPaths? = nil, brief: SessionBrief? = nil, hostedIdle: Duration = AgentTimeouts.hostedIdle,
        timing: Timing = .system
    ) {
        self.hostedIdle = hostedIdle
        self.timing = timing
        self.paths = paths
        connections = PiConnections(directory: socketDirectory, brief: brief, timing: timing)
        connections.bridge = self
    }

    public func start() throws { try connections.start() }

    public func stop() {
        turns.stop()
        connections.stop()
        controls = [:]
        for timer in idleTimers.values { timer.cancel() }
        idleTimers = [:]
        kept = []
        for subscriber in subscribers.values { subscriber.sink.finish() }
        subscribers = [:]
    }

    /// 桥上没有、进程还在的 Pi 会话：等它连回来（`PiConnections.returning`）
    func returning(_ sessionID: String) async -> Session.ID? { await connections.returning(sessionID) }

    /// 还不算醒的会话不在内：换好设置那一刻才出现。
    public func changes() -> AsyncStream<SessionChange> { subscribe(waking: false) }

    /// `waking`：连还不算醒的也要，只给起它、收它的那两处。
    func subscribe(waking: Bool) -> AsyncStream<SessionChange> {
        let id = UUID()
        return AsyncStream { continuation in
            subscribers[id] = (waking, continuation)
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.subscribers[id] = nil }
            }
        }
    }

    func emit(_ change: SessionChange) {
        for subscriber in subscribers.values where subscriber.waking || !change.waking { subscriber.sink.yield(change) }
        reviewHosted()
    }
}

extension Bridge {
    /// 受理即返回，不代表模型成功。
    /// 同一会话的 `send` 一次一句（`SessionGate`）；`abort` 不排队、还取消排着的发话；斜杠命令不排队（`/compact` 要等压完才确认，发话得能在它进行中打断它）。
    public func send(_ message: SessionMessage, to id: Session.ID) async throws {
        try await turns.run(id) { try await deliver(message, to: id) }
    }

    private func deliver(_ message: SessionMessage, to id: Session.ID) async throws {
        try Task.checkCancellation()
        let link = try control(id, needs: message.images.isEmpty ? [] : .images)
        guard let peer = session(id: id) else { throw BridgeError.sessionEnded }
        guard message.policy != .caller || !peer.occupied else { throw BridgeError.rejected(.busy) }
        do { try await link.send(message, in: id) }
        catch BridgeError.upgradingExtension {
            throw BridgeError.operationStarted(ShownText(BridgeError.upgradingExtension))
        }
    }

    public func remind(_ note: String, in id: Session.ID) async throws { try await control(id).remind(note, in: id) }

    /// 整行以 / 开头（不是抛 `rejected("bad_request")`）。Pi 执行了它就确认（处理函数的结果没有公开回执）；模板与 skill 是说的话，经 `send` 交出。
    /// 会话报的命令清单（`Session.commands`）里没有的抛 `rejected("unknown_command")`，必填参数没给抛 `rejected("missing_argument")`。
    public func command(_ line: String, opener: TurnOpener? = nil, in id: Session.ID) async throws {
        let link = try control(id)
        let name = try SlashLine(line).name
        guard session(id: id)?.commands.contains(where: { $0.name == name }) == true else { throw BridgeError.rejected(.unknownCommand) }
        try await link.command(line, opener: opener, in: id)
    }

    public func end(_ id: Session.ID) async throws {
        guard let target = session(id: id) else { throw BridgeError.sessionEnded }
        let ids = target.agent == .pi
            ? sessions.filter { $0.agent == .pi && $0.sessionID == target.sessionID }.map(\.id) : [id]
        try await withThrowingTaskGroup(of: Void.self) { group in
            for id in ids { group.addTask { try await self.endInstance(id) } }
            try await group.waitForAll()
        }
    }

    private func endInstance(_ id: Session.ID) async throws {
        let link = try control(id)
        let changes = subscribe(waking: true)
        try await link.end(id)
        try await withDeadline(AgentTimeouts.end, timing: timing, orThrow: BridgeError.notEnded) {
            for await change in changes {
                if case .ended(let ended, let reason) = change, ended.id == id {
                    if ended.agent == .pi, reason != .closed(reason: "quit") { throw BridgeError.notEnded }
                    return
                }
            }
            throw CancellationError()
        }
    }

    public func abort(_ id: Session.ID) async throws {
        let link = try control(id)
        turns.abort(id)
        try await link.abort(id)
    }

    public func retry(_ id: Session.ID) async throws {
        try await control(id, needs: .retry).retry(id)
    }

    public func answer(_ answer: AnswerValue, to promptID: String, in id: Session.ID) async throws {
        try await control(id).answer(answer, to: promptID, in: id)
    }

    public func configure(_ config: SessionConfig, in id: Session.ID) async throws {
        var config = config
        config.name = config.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard config.model != nil || config.thinking != nil || config.fast != nil || config.name != nil, config.name?.isEmpty != true else { throw BridgeError.rejected("bad_request") }
        let link = try control(id)
        if config.fast == true, let session = session(id: id) {
            let target = if let model = config.model { session.availableModels.first { $0.key == model } } else { session.model }
            guard target?.supportsFast == true else { throw BridgeError.unsupported }
        }
        try await link.configure(config, in: id)
    }

    /// Pi 看得到的号在会话的扩展里（`PiRuntime.refreshQuota`）：问每个在线、不在升级扩展的会话，各自报它的模型用到的号（扩展的 `QuotaFetcher`），报告经 `SessionChange.quota` 来。
    /// 没有在线会话就不问：只靠回复顺带更新的号（Pi 自带登录直连的 Claude、Codex）留着上次的观测。
    public func refreshPiQuota() async throws {
        let links = piQuotaSlots.compactMap { controls[$0.id] as? PiConnection }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for link in links { group.addTask { try await link.refreshQuota() } }
            var failure: (any Error)?
            while let result = await group.nextResult() { if case .failure(let error) = result { failure = failure ?? error } }
            if let failure { throw failure }
        }
    }

    /// 在线 Pi 会话看得到的号：变了就该再问一次
    public var piQuotaSources: [String] {
        piQuotaSlots.map { slot in
            let models = slot.session.availableModels + [slot.session.model].compactMap { $0 }
            return "\(slot.id)/\(models.map { "\($0.key.provider)/\($0.account?.source ?? $0.account?.scope ?? "")" }.sorted().joined(separator: "/"))"
        }.sorted()
    }

    private var piQuotaSlots: [Slot] { slots.filter { $0.session.agent == .pi && !$0.session.upgrading } }

    public func isTurnRunning(_ id: Session.ID) -> Bool { session(id: id)?.state.isTurnRunning ?? false }

    private func control(_ id: Session.ID, needs: AgentCapabilities = []) throws -> any SessionLink {
        guard let link = controls[id], let session = session(id: id) else { throw BridgeError.unknownSession(id) }
        guard session.capabilities.isSuperset(of: needs) else { throw BridgeError.unsupported }
        return link
    }
}
#endif
