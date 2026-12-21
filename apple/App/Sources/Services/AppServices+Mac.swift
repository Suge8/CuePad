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
            reportIssue(StartupIssue(String(localized: "Agent 接不进 CuePad：会话的状态与回复不会更新，重开 CuePad 再试"), error, stopsWork: true))
        }
        follow { [timing] in await self.historyStore.keepPruned(timing: timing) }
        startStrayFileCleanup()
        startDeliveryCleanup()
        startRuntimes()
        follow(stopping: { String(localized: "Agent 的状态不再记下：手机与 iPad 上的会话停在出错前，重开 CuePad 再试") }, stopsWork: true) {
            try await self.consumeSessionChanges(sessionChanges)
        }
        publishRemoteControl()
        follow(stopping: { String(localized: "这台 Mac 不再接手机与 iPad 发来的话：发了会一直等着") }, stopsWork: true, restartable: true) {
            try await self.executor.start()
        }
        follow(stopping: { String(localized: "项目绑定的文件夹不再同步给手机与 iPad") }) { try await self.startDirectoryBindings() }
        follow(stopping: { String(localized: "会话的去向不再按时重判：Cue 不再答的问题不会回到等你，做完的事的会话可能不休眠，重开 CuePad 再试") }) {
            [store, hostID] in
            try await store.followHostedSessions(from: store.hostWatch(on: hostID))
        }
        follow(stopping: { String(localized: "这台 Mac 在不在线不再同步：手机与 iPad 可能把它当成没开") }) { [presence, wakeNotifications] in
            try await presence.keep(notifications: wakeNotifications)
        }
        follow(stopping: { String(localized: "这台 Mac 开着哪一页不再同步给手机与 iPad") }) { [viewer, wakeNotifications] in
            try await viewer.keep(notifications: wakeNotifications)
        }
        follow(stopping: { String(localized: "这台 Mac 上能用哪些 Agent 不再同步给手机与 iPad") }) { [macAgents, wakeNotifications] in
            try await macAgents.keep(notifications: wakeNotifications)
        }
        follow(stopping: { String(localized: "这台 Mac 的技能与规则不再同步给手机与 iPad") }) { [library] in
            try await library.keep()
        }
        startCue()
        startSync()
        startRelay()
        startActivityPushes()
        startSpeechClock()
        startSessionFeed()
        startAccountQuotas()
        startAlerts()
    }

    private func startRuntimes() {
        for (agent, runtime) in runtimes where !runtimeIndexes(agent) {
            do {
                try runtime.start()
            } catch {
                reportIssue(StartupIssue(String(localized: "\(agent.name) 没能接上：用它的会话这会儿开不了，重开 CuePad 再试"), error))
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

    func followNetwork() {
        let online = NetworkReturns.online()
        follow {
            for await online in online where online != self.online { self.online = online }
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

    private var cueName: String { cueFeed.read?.digest.name ?? CueProfile.defaultName }

    private func startCue() {
        follow(stopping: { String(localized: "\(self.cueName) 停下不值班了：对它说的话、定时都没人接") }, stopsWork: true, restartable: true) {
            try await self.cue.follow()
        }
        follow(stopping: { String(localized: "\(self.cueName) 回你话时不再发通知") }) { try await self.cue.followNotifications() }
    }


    func register(_ hotkey: GlobalHotkey) {
        if !hotkeys.contains(where: { $0 === hotkey }) { hotkeys.append(hotkey) }
        guard !DebugHooks.scripted else { return }
        do {
            try hotkey.registerSaved()
        } catch {
            reportIssue(StartupIssue(
                String(localized: "快捷键 \(ShortcutText.display(hotkey.accelerator))（\(hotkey.label)）没能注册，可能被别的 App 占了，可在设置里换一个"), error))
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
            await reportIssue(StartupIssue(String(localized: "一个会话文件要从头重读，对话出来得慢一些"), detail: "\(file.path)：\(error)"))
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
                        reportIssue(StartupIssue(String(localized: "断开 \(agent.name) 后，它的会话没能从列表里拿掉"), error))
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
        if let indexer = HistoryIndexer(
            agent: agent, paths: paths, transcriptWindow: Chat.transcriptWindow, files: store.files,
            start: { [weak self] file in await self?.loadHistoryStart(for: file) }) {
            let scope = connected ? .all : await hostedScope(of: agent)
            let events = agent.confirmsFromHistory
                ? indexer.events(following: deliveryHistoryFiles(), scope: scope)
                : indexer.events(following: bridge.sessionFiles, scope: scope)
            return await consumeHistory(events, agent: agent)
        }
        guard connected, let runtime = runtimes[agent] else { return }
        do {
            try runtime.start()
        } catch {
            return reportIssue(StartupIssue(String(localized: "\(agent.name) 没能接上：用它的会话这会儿开不了，重开 CuePad 再试"), error))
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
            reportIssue(StartupIssue(String(localized: "\(agent.name) 在后台跑过的会话没读出来，列表里会少几条"), error))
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
            for failure in await historyStore.persist(pending) {
                reportIssue(StartupIssue(String(localized: "一个会话的新内容没能记下，列表与搜索里会缺"), detail: "\(failure.file.path)：\(failure.error)"))
            }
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
                pending.append(update)
                if backfilling {
                    if pending.count >= Self.backfillBatch { await flush() }
                } else if !update.messages.isEmpty || update.renamed {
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
                do {
                    guard try await historyStore.backfillFinished(files, of: agent) else { continue }
                    try await stateRecorder.dropUnindexedHosted(of: agent)
                } catch {
                    reportIssue(StartupIssue(String(localized: "已删掉的会话没能从列表里拿掉"), error))
                }
            }
        }
        await flush()
    }
}

#endif
