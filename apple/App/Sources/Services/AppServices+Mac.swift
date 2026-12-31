#if os(macOS)
import AppKit
import CueBridge
import CueStore
import CueSync
import Foundation
import os

extension AppServices {
    func start() {
        Self.raiseFileLimit()
        register(hotkey)
        startDiagnostics()
        let sessionChanges = bridge.changes()
        do {
            try bridge.start()
        } catch {
            reportIssue(StartupIssue(String(localized: "Agent 无法连接 CuePad，会话已停止更新。请重新打开 CuePad"), error, stopsWork: true))
        }
        follow { [timing] in await self.historyStore.keepPruned(timing: timing) }
        startThumbs()
        startDailyCleanup()
        startRuntimes()
        follow(stopping: { String(localized: "Agent 状态已停止保存，手机与 iPad 上可能过时。请重新打开 CuePad") }, stopsWork: true) {
            try await self.consumeSessionChanges(sessionChanges)
        }
        publishRemoteControl()
        follow(stopping: { String(localized: "这台 Mac 已停止接收手机与 iPad 的消息") }, stopsWork: true, restartable: true) {
            try await self.executor.start()
        }
        follow(stopping: { String(localized: "任务修改后，不会再自动通知正在做它的会话") }, restartable: true) { try await self.executor.followTaskChanges() }
        follow(stopping: { String(localized: "项目文件夹已停止同步到手机与 iPad") }) { try await self.startDirectoryBindings() }
        follow(stopping: { String(localized: "会话状态已停止自动检查，「等你」与休眠可能不准。请重新打开 CuePad") }) {
            [store, hostID] in
            try await store.followHostedSessions(from: store.hostWatch(on: hostID))
        }
        follow(stopping: { String(localized: "这台 Mac 的在线状态已停止同步，手机上可能显示离线") }) { [presence, wakeNotifications] in
            try await presence.keep(notifications: wakeNotifications)
        }
        follow(stopping: { String(localized: "这台 Mac 打开的页面已停止同步到手机与 iPad") }) { [viewer, wakeNotifications] in
            try await viewer.keep(notifications: wakeNotifications)
        }
        follow(stopping: { String(localized: "这台 Mac 的 Agent 列表已停止同步到手机与 iPad") }) { [macAgents, wakeNotifications] in
            try await macAgents.keep(notifications: wakeNotifications)
        }
        follow(stopping: { String(localized: "这台 Mac 的技能与规则已停止同步到手机与 iPad") }) { [library] in
            try await library.keep()
        }
        follow(stopping: { String(localized: "项目文件夹里的内容已停止同步到手机与 iPad") }) { [folders] in try await folders.keep() }
        startCue()
        follow(stopping: { String(localized: "因断网、登录或额度停下的会话，不会再自动继续") }, restartable: true) { [recovery, wakeNotifications] in
            try await recovery.follow(wakes: wakeNotifications)
        }
        startSync()
        startRelay()
        startActivityPushes()
        startSpeechClock()
        startSessionFeed()
        startAccountQuotas()
        startTokens()
        startAlerts()
    }

    /// 会话文件里有新写的就记进账，隔一会儿一次：一轮里每次请求都写一行，不必行行上传。
    private func startTokens() {
        let reader = TokenReader(paths: paths, store: store, host: hostID)
        follow(stopping: { String(localized: "token 用量已停止统计") }, restartable: true) { [tokensDue, settings, timing] in
            for await _ in tokensDue.stream {
                try await reader.catchUp(settings.connectedAgents)
                try await timing.sleep(Self.tokenPace)
            }
        }
    }

    private static let tokenPace = Duration.seconds(60)

    private func startRuntimes() {
        for (agent, runtime) in runtimes where !runtimeIndexes(agent) {
            do {
                try runtime.start()
            } catch {
                reportIssue(StartupIssue(String(localized: "\(agent.name) 启动失败，暂时无法打开它的会话。请重新打开 CuePad"), error))
            }
        }
        follow { await self.indexAgents() }
        follow { await self.forgetDisconnectedQuotas() }
    }

    func startWakeSync() {
        let wakes = wakeNotifications.notifications(named: NSWorkspace.didWakeNotification)
        follow {
            for await _ in wakes { await self.syncing.syncNow() }
        }
    }

    /// 主线程上的部分（后台任务、Pi 连接、全局快捷键）在这里同步做完；返回的等待只涉及不在主线程上的组件
    /// （远程投送执行器、同步），整体最多等 `limit`，自身不需要主线程：退出可能发生在主线程被占住时
    /// （在主线程上的任务里调用 terminate，系统在嵌套的事件循环里等回复，主线程上排队的任务轮不到）。
    /// 卡住、失败或缺少云端确认都记进日志（`ShutdownSteps`）。
    func beginShutdown(within limit: Duration = .seconds(2)) -> @Sendable () async -> Void {
        let hosted = runtimes.values.map { $0.stop() }
        let hostedExit: @Sendable () async -> Void = { for exit in hosted { await exit() } }
        bridge.stop()
        hotkey.unregister()
        let signingOff = Task.detached { [presence] in try await presence.signOff() }
        let leaving = Task.detached { [viewer] in try await viewer.signOff() }
        let halted = halt()
        return { @concurrent in
            await ShutdownSteps.run(halted.steps + [
                ("同步", {
                    _ = await signingOff.result
                    _ = await leaving.result
                    await halted.stopSync()
                }),
                ("这台 Mac 离线的记录", {
                    guard try await signingOff.value else { throw ShutdownSteps.UploadUnconfirmed() }
                }),
                ("这台 Mac 离开会话的记录", {
                    guard try await leaving.value != false else { throw ShutdownSteps.UploadUnconfirmed() }
                }),
                ("后台托管的 Agent", hostedExit),
            ], within: limit)
        }
    }

    private var cueName: String { cueFeed.read.digest.name }

    private func startCue() {
        follow(stopping: { String(localized: "\(self.cueName) 已停止运行，消息与定时不会处理") }, stopsWork: true, restartable: true) {
            try await self.cue.follow()
        }
        follow(stopping: { String(localized: "\(self.cueName) 的回复已停止通知") }) { try await self.cue.followNotifications() }
    }


    func register(_ hotkey: GlobalHotkey) {
        if !hotkeys.contains(where: { $0 === hotkey }) { hotkeys.append(hotkey) }
        guard !DebugHooks.scripted else { return }
        do {
            try hotkey.registerSaved()
        } catch {
            reportIssue(StartupIssue(
                String(localized: "快捷键 \(ShortcutText.display(hotkey.accelerator))（\(hotkey.label)）注册失败，可能被其他 App 占用。请在设置里更换"), error))
        }
    }


    /// 设置里录新组合键期间全部让出：系统把注册着的组合直接吃掉，录的那一行收不到按键，按到自己占着的只会触发它。
    func suspendHotkeys() { hotkeys.forEach { $0.unregister() } }

    func resumeHotkeys() { hotkeys.forEach(register) }

    func rebind(_ hotkey: GlobalHotkey, to accelerator: String) throws {
        if let other = hotkeys.first(where: { $0 !== hotkey && $0.accelerator == accelerator }) { throw HotkeyError.taken(other.label) }
        try hotkey.set(accelerator)
    }

    nonisolated func loadHistoryStart(for file: URL) async -> HistoryStart? {
        do {
            return try await historyStore.start(for: file)
        } catch {
            await reportIssue(StartupIssue(String(localized: "一个会话需要重新读取，打开会慢一些"), detail: "\(file.path)：\(error)"))
            return nil
        }
    }

    private func indexAgents() async {
        var indexing: [AgentKind: (connected: Bool, task: Task<Void, Never>)] = [:]
        defer { for entry in indexing.values { entry.task.cancel() } }
        let statuses = Observations { [settings] in AgentKind.allCases.map { settings.connectedAgents.contains($0) } }
        for await connected in statuses {
            for (agent, isConnected) in zip(AgentKind.allCases, connected) {
                guard indexing[agent]?.connected != isConnected else { continue }
                if let previous = indexing.removeValue(forKey: agent) {
                    previous.task.cancel()
                    await previous.task.value
                }
                if !isConnected {
                    do {
                        try await historyStore.forget(agent)
                    } catch {
                        reportIssue(StartupIssue(String(localized: "\(agent.name) 已断开，但列表里仍有它的会话"), error))
                    }
                }
                indexing[agent] = (isConnected, Task { await self.index(agent, connected: isConnected) })
            }
        }
    }

    /// 文件描述符的软上限放到这台 Mac 允许的最大：图形应用默认只有 256，在线会话每个占一条桥上的连接，
    /// 会话文件再占一个（历史索引当场盯着它，`FileFollower`）。
    private static func raiseFileLimit() {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0, limit.rlim_cur < rlim_t(OPEN_MAX) else { return }
        limit.rlim_cur = min(limit.rlim_max, rlim_t(OPEN_MAX))
        setrlimit(RLIMIT_NOFILE, &limit)
    }

    private func runtimeIndexes(_ agent: AgentKind) -> Bool { paths.sessionsDirectory(of: agent) == nil }

    /// 用户去找会话（侧栏里点项目、从项目开新会话）：会话没有事件可跟的家重列一次（`AgentRuntime.recheck`）
    func relistSessions() { for runtime in runtimes.values { runtime.recheck() } }

    private func index(_ agent: AgentKind, connected: Bool) async {
        if let indexer = indexers[agent] {
            let scope = connected ? .all : await hostedScope(of: agent)
            return await consumeHistory(indexer.events(following: deliveryHistoryFiles(), scope: scope), agent: agent)
        }
        guard connected, let runtime = runtimes[agent] else { return }
        do {
            try runtime.start()
        } catch {
            return reportIssue(StartupIssue(String(localized: "\(agent.name) 启动失败，暂时无法打开它的会话。请重新打开 CuePad"), error))
        }
        let (untilCancelled, held) = AsyncStream<Never>.makeStream()
        for await _ in untilCancelled {}
        held.finish()
        await runtime.stop()()
    }

    /// 会话文件里读不懂的行（`ChatNotice.unreadable`，对话里已留了一句）：诊断里记下是哪家、哪一版、哪个文件，上游改了格式时好查。
    private func noteUnreadable(_ update: HistoryUpdate) {
        guard update.messages.contains(where: { $0.notice == .unreadable }) else { return }
        let version = if case .found(let version?)? = agents.status(update.agent)?.presence { version.description } else { "版本未知" }
        Self.log.error(
            "\(update.agent.name, privacy: .public) \(version, privacy: .public) 的会话文件有读不懂的行：\(update.file.lastPathComponent, privacy: .public)，到这里共 \(update.checkpoint.unreadable) 行")
    }

    private func hostedScope(of agent: AgentKind) async -> HistoryScope {
        do {
            return try await historyStore.hostedScope(of: agent)
        } catch {
            reportIssue(StartupIssue(String(localized: "\(agent.name) 的部分后台会话读取失败，列表可能不完整"), error))
            return .sessions([])
        }
    }

    static let backfillBatch = 200

    static let progressPace = Duration.seconds(1)

    private enum HistoryStep {
        case event(HistoryEvent)
        case due
    }

    func consumeHistory(_ events: AsyncStream<HistoryEvent>, agent: AgentKind) async {
        await historyStore.beginBackfill()
        var pending: [HistoryUpdate] = []
        var backfilling = true
        var due: Task<Void, Never>?
        let (steps, step) = AsyncStream<HistoryStep>.makeStream()
        let forwarding = Task {
            for await event in events { step.yield(.event(event)) }
            step.finish()
        }
        defer {
            forwarding.cancel()
            due?.cancel()
        }
        func flush() async {
            guard !pending.isEmpty else { return }
            let (failed, broken) = await historyStore.persist(pending)
            for failure in failed {
                reportIssue(StartupIssue(String(localized: "一个会话的新内容保存失败，列表与搜索里会缺"), detail: "\(failure.file.path)：\(failure.error)"))
            }
            for update in broken { indexers[agent]?.restore(update.sessionID, in: update.file) }
            pending.removeAll()
        }
        for await next in steps {
            switch next {
            case .due:
                due = nil
                await flush()
            case .event(.updated(let update)):
                noteUnreadable(update)
                bridge.read(update)
                tokensDue.continuation.yield()
                pending.append(update)
                if pending.count >= Self.backfillBatch || !backfilling && (!update.messages.isEmpty || update.renamed) {
                    due?.cancel()
                    due = nil
                    await flush()
                } else if due == nil {
                    due = Task { [timing] in
                        guard (try? await timing.sleep(Self.progressPace)) != nil else { return }
                        step.yield(.due)
                    }
                }
            case .event(.backfillFinished(let files)):
                await flush()
                backfilling = false
                tokensDue.continuation.yield()
                do {
                    guard try await historyStore.backfillFinished(files, of: agent) else { continue }
                    try await stateRecorder.dropUnindexedHosted(of: agent)
                } catch {
                    reportIssue(StartupIssue(String(localized: "已删除的会话从列表移除失败"), error))
                }
            }
        }
        await flush()
    }
}

#endif
