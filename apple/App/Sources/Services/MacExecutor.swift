#if os(macOS)
import CueBridge
import CueStore
import Foundation

final class MacExecutor {
    let store: CueStore
    let bridge: Bridge
    private let runtimes: [AgentKind: any AgentRuntime]
    private let indexers: [AgentKind: HistoryIndexer]
    let hostID: String
    private let workspaces: Workspaces
    let recorder: StateRecorder
    private let library: AgentLibraryFiles
    private let folders: FolderKeeper
    let brief: SessionBrief
    private let fetchFile: FileFetching
    private let refreshQuota: AccountQuotas.Query
    private let reportIssue: @MainActor (AppServices.StartupIssue) -> Void
    private var running: DeliveryExecutor?

    init(
        store: CueStore, bridge: Bridge, runtimes: [AgentKind: any AgentRuntime], indexers: [AgentKind: HistoryIndexer], hostID: String,
        workspaces: Workspaces, recorder: StateRecorder, library: AgentLibraryFiles, folders: FolderKeeper, brief: SessionBrief, fetchFile: @escaping FileFetching,
        refreshQuota: @escaping AccountQuotas.Query,
        reportIssue: @escaping @MainActor (AppServices.StartupIssue) -> Void
    ) {
        self.store = store
        self.bridge = bridge
        self.runtimes = runtimes
        self.indexers = indexers
        self.hostID = hostID
        self.workspaces = workspaces
        self.recorder = recorder
        self.library = library
        self.folders = folders
        self.brief = brief
        self.fetchFile = fetchFile
        self.refreshQuota = refreshQuota
        self.reportIssue = reportIssue
    }

    func start() async throws {
        guard running == nil else { return }
        let executor = DeliveryExecutor(store: store, hostID: hostID, timing: store.timing, onIssue: { [reportIssue] error in
            let issue = AppServices.StartupIssue(String(localized: "手机或 iPad 的一条消息未处理完：资料库读写出错"), error)
            Task { @MainActor in reportIssue(issue) }
        }, fetchFile: { [fetchFile] key in _ = try await fetchFile(key) }, recover: { [weak self] request in
            guard let self else { return .unconfirmed(DeliveryRequest.interruptedReason) }
            let outcome = await self.confirmation().recover(request)
            return request.mode == .known(.start) ? DeliveryRefusal.afterStarting(outcome) : outcome
        }, preparation: { [bridge] request in
            await MacDeliveryPreparation(bridge: bridge).current(request)
        }) { [weak self] request, access in
            guard let self else { return .failed(ShownText("这台 Mac 上的 CuePad 正在退出")) }
            return await self.run(request, access: access)
        }
        running = executor
        do { try await executor.start() }
        catch { running = nil; throw error }
    }

    func beginStop() -> @Sendable () async -> Void {
        let executor = running
        running = nil
        return { await executor?.stop() }
    }

    private func run(_ request: DeliveryRequest, access: DeliveryAdmission.Access) async -> DeliveryOutcome {
        do {
            if try await store.refusesRemote(request.id) { return .failed(RemoteControl.refusal) }
            guard try await store.mayBeginDelivery(request.id) else { return .failed(DeliveryPreparation.abandoned) }
            return try await perform(request, access: access)
        } catch {
            AppServices.log.error("投送请求 \(request.id, privacy: .public) \(request.mode.rawValue, privacy: .public) 没成：\(String(describing: error), privacy: .public)")
            return DeliveryRefusal.outcome(request.mode, error)
        }
    }

    private func perform(_ request: DeliveryRequest, access: DeliveryAdmission.Access) async throws -> DeliveryOutcome {
        guard let mode = request.mode.known else { throw SendError.unsupportedMode(request.mode.rawValue) }
        switch mode {
        case .withdraw: preconditionFailure("撤回由 DeliveryExecutor 在库里办，不交给这里")
        case .start: return try await startSession(request)
        case .transcript: return try await restoreTranscript(of: request.content)
        case .step, .liveStep:
            return try await AppServices.fillStep(request, in: store) { [store, runtimes] calls, session in
                try await AppServices.stepDetail(calls, of: session, in: store, runtimes: runtimes)
            }
        case .bind: try await bindFolder(request)
        case .quota: if let failure = await refreshQuota() { return .failed(failure) }
        case .end: try await end(request)
        case .stop: try await stop(request.target)
        case .retry: try await bridge.retry(connect(request.target, access: access).id)
        case .answer: try await answer(request, access: access)
        case .config: try await configure(request, access: access)
        case .command: try await runCommand(request, access: access)
        case .send: return try await deliver(request, access: access)
        case .tidy:
            guard let orders = request.tidyOrders else { throw SendError.unsupportedMode(request.mode.rawValue) }
            _ = try await library.tidy(orders)
        case .libraryEdit:
            guard let edit = request.libraryEdit else { throw SendError.unsupportedMode(request.mode.rawValue) }
            guard case .folder(let project, _) = edit.file else { try await library.write(edit); break }
            // 写没写成，都先把此刻的那份送出去再回执：手机说「已保存」时文件夹里也是新的，撞了时新的已经到了、能当场合
            let written: Result<Void, any Error>
            do { written = .success(try await library.write(edit)) } catch { written = .failure(error) }
            // 没送成的原因它自己记在那份里，不算这次没写成
            try? await folders.refresh(project)
            try written.get()
        }
        return .succeeded
    }


    private func deliver(_ request: DeliveryRequest, access: DeliveryAdmission.Access) async throws -> DeliveryOutcome {
        let (_, id) = try await connect(request.target, access: access)
        await bridge.alignTitle(of: id, store: store)
        guard let session = bridge.session(id: id) else { throw BridgeError.unknownSession(id) }
        return try await send(request.content, of: request, to: session)
    }

    private func confirmation(changed: [UUID] = []) -> DeliveryConfirmation {
        DeliveryConfirmation(store: store, bridge: bridge) { [self] request, sessionID in
            let target = SendTarget(kind: .piSession, name: request.target.name, ref: sessionID)
            let id = try await connect(target, access: .resumable).id
            guard let session = bridge.session(id: id) else { throw BridgeError.sessionEnded }
            // 更新前起的扩展还不认编号：再交会落两遍，等它歇下换上新的
            guard session.takesAgain else { return id }
            try await bridge.send(message(request.launch?.prompt ?? request.content, of: request, to: session, changed: changed), to: id)
            return id
        }
    }

    private func message(_ content: String, of request: DeliveryRequest, to session: CueBridge.Session, changed: [UUID]) async throws -> SessionMessage {
        try DeliveryMessage.make(
            content, request: request, session: session, files: store.files, from: try await sender(of: request, to: session.sessionID), changed: changed, brief: brief)
    }

    private func send(_ content: String, of request: DeliveryRequest, to session: CueBridge.Session) async throws -> DeliveryOutcome {
        guard try await store.mayBeginDelivery(request.id) else { return .failed(DeliveryPreparation.abandoned) }
        try Task.checkCancellation()
        let changed = try await store.claimTaskChange(of: session.sessionID, saying: request)
        let handed: SendOutcome
        do {
            handed = try await bridge.send(message(content, of: request, to: session, changed: changed.cards), to: session.id)
        } catch {
            let refused = DeliveryRefusal.definitelyNotHanded(request.mode, error)
            if refused { try await store.returnTaskChange(changed) }
            guard session.confirmsFromHistory, !refused else { throw error }
            AppServices.log.notice("交 \(request.id, privacy: .public) 时断了，接着对账：\(String(describing: error), privacy: .public)")
            return try await follow(session, changed: changed.cards, through: nil)
        }
        do {
            try await store.linkDeliveredCard(request, toSession: session.sessionID)
        } catch {
            reportIssue(AppServices.StartupIssue(String(localized: "已发出的消息与灵感关联失败"), error))
        }
        // 并进去的，Agent 收下就算送到：做完手上那一步才落进对话，那一步可能要跑很久
        guard handed == .joined || !session.confirmsFromHistory else {
            return try await follow(session, changed: changed.cards, through: session.id)
        }
        await record(content, of: request, to: session.sendTarget)
        return .succeeded
    }

    private func follow(_ session: CueBridge.Session, changed: [UUID], through connection: CueBridge.Session.ID?) async throws -> DeliveryOutcome {
        if let file = session.sessionFile {
            try await store.seedSession(IndexedSession(
                id: session.sessionID, path: file.path, cwd: session.cwd.path, title: session.displayName,
                lastActivityAt: session.snapshot(title: session.displayName, projectID: nil).times.stateSince, agent: session.agent), host: hostID)
        }
        return confirmation(changed: changed).follow(session.sessionID, through: connection)
    }

    private func sender(of request: DeliveryRequest, to session: String) async throws -> DeliveryMessage.Sender {
        guard let caller = request.caller else { return .user(calls: try await store.sessionState(session)?.calledBy == nil) }
        return .caller(try await store.sessionNames([caller])[caller] ?? caller)
    }

    private func record(_ content: String, of request: DeliveryRequest, to target: SendTarget) async {
        guard request.mode.known?.landsAsMessage == true else { return }
        do {
            try await store.recordDelivery(request, content: content, to: target)
        } catch {
            reportIssue(AppServices.StartupIssue(String(localized: "消息已发给 Agent，但发送记录保存失败"), error))
        }
    }

    /// 作答、改会话设置与斜杠命令交给扩展，不是发出去的内容，不记发送记录。
    private func answer(_ request: DeliveryRequest, access: DeliveryAdmission.Access) async throws {
        guard let answer = request.answer else { throw SendError.unsupportedMode(request.mode.rawValue) }
        let (_, id) = try await connect(request.target, access: access)
        try await bridge.answer(answer.value, to: answer.promptID, in: id)
    }

    /// 会话睡着时换模型、思考强度、加速只记下，不叫醒它；改名要叫醒：Pi 只在活着的进程里写会话名。
    private func configure(_ request: DeliveryRequest, access: DeliveryAdmission.Access) async throws {
        guard let config = request.config else { throw SendError.unsupportedMode(request.mode.rawValue) }
        let ref = try sessionID(of: request.target)
        if config.name == nil, bridge.awake(sessionID: ref) == nil, try await store.configureAsleep(config, session: ref) { return bridge.hold([ref]) }
        let (_, id) = try await connect(request.target, access: access)
        try await bridge.configure(config, in: id)
    }

    private func runCommand(_ request: DeliveryRequest, access: DeliveryAdmission.Access) async throws {
        let content = SendContent(stored: request.content)
        let (ref, id) = try await connect(request.target, access: access)
        await bridge.alignTitle(of: id, store: store)
        let line = try content.agentText(from: store.files, imagesAsFiles: true).trimmingCharacters(in: .whitespacesAndNewlines)
        try await bridge.command(line, opener: TurnOpener(delivery: request.id, cue: request.isFromCue), in: id)
        do { try await store.linkDeliveredCard(request, toSession: ref) } catch {
            reportIssue(AppServices.StartupIssue(String(localized: "已发出的消息与灵感关联失败"), error))
        }
    }

    /// 要对它说话：没醒的叫醒，他睡着时选的设置都换好了。换不成就叫不醒、这句不交，不悄悄照旧模型说。
    private func connect(_ target: SendTarget, access: DeliveryAdmission.Access) async throws -> (sessionID: String, id: CueBridge.Session.ID) {
        let ref = try sessionID(of: target)
        if let live = bridge.awake(sessionID: ref) { return (ref, live.id) }
        if case .existingOnly = access { throw SendError.sessionNotOnThisMac(target.name) }
        guard let indexed = try await store.indexedSession(ref) else { throw SendError.sessionNotOnThisMac(target.name) }
        try requireDirectory(URL(filePath: indexed.cwd, directoryHint: .isDirectory))
        try Task.checkCancellation()
        let runtime = try runtime(indexed.agent)
        guard let chosen = try await store.wakeConfig(of: ref) else { return (ref, try await runtime.resume(indexed)) }
        return (ref, try await bridge.wake(ref, as: chosen) { try await runtime.resume(indexed) })
    }

    private func runtime(_ agent: AgentKind) throws -> any AgentRuntime {
        guard let runtime = runtimes[agent] else { throw AgentRuntimeError.notInstalled(agent) }
        return runtime
    }

    // MARK: 不指向某个会话的请求（除开新会话的开场白外不写发送记录）

    /// 目录由本机按项目绑定的文件夹解析；这台 Mac 上还没绑的，先建好工作区并绑定（`workspace(of:)`）。
    /// 模型、思考强度是 Pi 的启动参数，一步生效：模型无效时 Pi 起不来，请求整体失败、不留会话。
    /// 开场的话带着这条请求的 id（对话据此认出它），并记发送记录（同 `deliver`：请求清理后对话仍认得出是谁说的）。
    private func startSession(_ request: DeliveryRequest) async throws -> DeliveryOutcome {
        guard let launch = request.launch else { throw SendError.unsupportedMode(request.mode.rawValue) }
        // 叫来帮忙的开在叫它的那条的文件夹里：那条可能在项目的另一个检出里干活
        let beside = request.caller.flatMap { bridge.session(sessionID: $0)?.cwd }
        let directory = if let beside { beside } else { try await workspace(of: launch.project) }
        try requireDirectory(directory)
        let clock = ContinuousClock(), began = clock.now
        let id = try await runtime(launch.agent).open(
            in: directory, launchToken: launch.token, name: launch.name, model: launch.model, thinking: launch.thinking)
        if launch.fast || bridge.session(id: id)?.fast == true {
            do { try await bridge.configure(SessionConfig(fast: launch.fast), in: id) }
            catch { try? await bridge.end(id); throw error }
        }
        let opened = clock.now
        defer {
            AppServices.log.notice(
                "开新会话（\(launch.agent.rawValue, privacy: .public)）：起进程上桥 \(began.duration(to: opened), privacy: .public)，送开场 \(opened.duration(to: clock.now), privacy: .public)")
        }
        if let opening = launch.prompt?.trimmingCharacters(in: .whitespacesAndNewlines), !opening.isEmpty {
            guard let session = bridge.session(id: id) else {
                return .unconfirmed(ShownText("会话已经启动，但连接已断开，不会自动再开一个"))
            }
            do {
                return DeliveryRefusal.afterStarting(try await send(opening, of: request, to: session))
            } catch {
                AppServices.log.error("会话已创建，开场消息未确认 \(request.id, privacy: .public)：\(String(describing: error), privacy: .public)")
                return .unconfirmed(ShownText(error))
            }
        }
        return .succeeded
    }

    /// 他点开的会话没有对话：抹掉库里的「整段」，叫读它的那一处从头读，它再记上就是办成了。会话可能很大，等的工夫不挡后面的请求
    private func restoreTranscript(of sessionID: String) async throws -> DeliveryOutcome {
        guard let session = try await store.indexedSession(sessionID) else { throw SendError.sessionFileMissing }
        let indexer = indexers[session.agent], runtime = try runtime(session.agent)
        guard indexer == nil || FileManager.default.isReadableFile(atPath: session.path) else { throw SendError.sessionFileMissing }
        try await store.markTranscriptBroken(of: sessionID)
        return .confirming { [store] request in
            do {
                return try await withThrowingTaskGroup(of: DeliveryOutcome.self) { group in
                    group.addTask {
                        if let indexer { indexer.restore(sessionID, in: URL(filePath: session.path)) } else { try await runtime.restoreTranscript(of: session) }
                        for try await whole in store.observe({ try $0.isTranscribed(sessionID) }) where whole { return .succeeded }
                        throw CancellationError()
                    }
                    group.addTask {
                        try await store.timing.sleepUntil(request.deadlineAt ?? store.timing.now())
                        return .unconfirmed(Speech.unconfirmedReason)
                    }
                    defer { group.cancelAll() }
                    return try await group.next()!
                }
            } catch {
                return DeliveryRefusal.outcome(request.mode, error)
            }
        }
    }

    private func bindFolder(_ request: DeliveryRequest) async throws {
        guard let bind = request.bind else { throw SendError.unsupportedMode(request.mode.rawValue) }
        guard let folder = bind.folder else { return try await store.setDirectory(nil, for: bind.project) }
        let directory = try await directory(of: folder)
        try requireDirectory(directory)
        try await store.setDirectory(directory.path, for: bind.project)
    }

    private func workspace(of project: UUID) async throws -> URL {
        if let path = try await store.directory(of: project) { return URL(filePath: path, directoryHint: .isDirectory) }
        guard let project = try await store.project(project) else { throw SendError.projectNotHere }
        let directory = workspaces.directory(for: project)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try await store.setDirectory(directory.path(percentEncoded: false), for: project.id)
        return directory
    }

    private func requireDirectory(_ directory: URL) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw SendError.directoryMissing(directory.lastPathComponent)
        }
    }

    private func directory(of folder: FolderSource) async throws -> URL {
        switch folder {
        case .project(let id):
            guard let path = try await store.directory(of: id) else {
                throw SendError.noCodeDirectory(try await store.project(id)?.name ?? "")
            }
            return URL(filePath: path, directoryHint: .isDirectory)
        case .besideSession(let sessionID):
            if let live = bridge.session(sessionID: sessionID) { return live.cwd }
            guard let indexed = try await store.indexedSession(sessionID) else { throw SendError.sessionFileMissing }
            return URL(filePath: indexed.cwd, directoryHint: .isDirectory)
        }
    }
}
#endif
