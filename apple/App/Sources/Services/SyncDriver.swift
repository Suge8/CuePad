import CueStore
import CueSync
import Foundation

@Observable
final class SyncDriver {
    private(set) var state: SyncState
    /// 界面与编辑器说一份附件在传、断了、没取成，都只看这里；刚开始取的（`Pending.delay` 之内）不在里面：多半一下就到，说了只是闪。
    private(set) var fileTransfers: [String: FileTransfer] = [:]
    @ObservationIgnored private var fetchesBegan: [String: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var showingFetches: Task<Void, Never>?
    private(set) var conflicts: [CardConflict] = []
    private var syncNowWaits = 0 { didSet { followLasting() } }
    var isSyncingNow: Bool { syncNowWaits > 0 }
    /// 在拉的（`beginSyncNow` 起的），不管等界面的上限到没到
    @ObservationIgnored private var pulls = 0
    @ObservationIgnored private var catching = false
    /// 上一次追赶结束时数到的提交号（`CueStore.commits`）
    @ObservationIgnored private var caughtUp = 0
    private let catchUp = Lasting()
    private let round = Lasting()
    var syncLasting: Bool { round.value }

    @ObservationIgnored let engine: (any SyncControlling)?
    @ObservationIgnored private let store: CueStore
    @ObservationIgnored private let timing: Timing
    @ObservationIgnored private let speechClock: SpeechClock
    @ObservationIgnored private let localHost: String?
    @ObservationIgnored private let tasks: Followers
    @ObservationIgnored private var polling: Task<Void, Never>?
    @ObservationIgnored private var connected = false
    @ObservationIgnored private let cadence: @MainActor () -> SyncPoller.Cadence?
    @ObservationIgnored private let statusChanged: @MainActor (SyncStatus) -> Void
    @ObservationIgnored private let report: @MainActor (AppServices.StartupIssue) -> Void

    init(
        engine: (any SyncControlling)?, status: SyncStatus, store: CueStore, timing: Timing, speechClock: SpeechClock, localHost: String?, tasks: Followers,
        cadence: @escaping @MainActor () -> SyncPoller.Cadence?, statusChanged: @escaping @MainActor (SyncStatus) -> Void,
        report: @escaping @MainActor (AppServices.StartupIssue) -> Void
    ) {
        self.engine = engine
        self.cadence = cadence
        self.statusChanged = statusChanged
        self.report = report
        state = SyncState(status: status, issues: [])
        self.store = store
        self.timing = timing
        self.speechClock = speechClock
        self.localHost = localHost
        self.tasks = tasks
    }

    func startSync() {
        guard let engine else { return }
        connectSync()
        tasks.add {
            for await state in engine.stateUpdates {
                if state.hearsOthers != self.state.hearsOthers { await self.store.reachMacs(state.hearsOthers) }
                self.apply(state)
            }
        }
        tasks.add {
            for await transfers in engine.fileTransfers { self.show(transfers) }
        }
        tasks.add {
            do {
                for try await conflicts in self.store.observe({ try $0.conflicts() }) { self.conflicts = conflicts }
            } catch where !Task.isCancelled {
                self.report(AppServices.StartupIssue(String(localized: "同步冲突已停止更新"), error))
            } catch {}
        }
        startPolling()
    }

    private func show(_ transfers: [String: FileTransfer]) {
        let now = ContinuousClock.now
        fetchesBegan = transfers.filter(\.value.fetching).reduce(into: [:]) { $0[$1.key] = fetchesBegan[$1.key] ?? now }
        let fresh = fetchesBegan.filter { now - $0.value < Pending.delay }
        let shown = transfers.filter { fresh[$0.key] == nil }
        if shown != fileTransfers { fileTransfers = shown }
        showingFetches?.cancel()
        guard let next = fresh.values.min() else { return }
        showingFetches = Task {
            guard (try? await Task.sleep(until: next + Pending.delay, clock: .continuous)) != nil else { return }
            show(transfers)
        }
    }

    func connectSync() {
        guard let engine, !connected else { return }
        connected = true
        Task { @concurrent in await engine.start() }
        beginSyncNow()
    }

    private func apply(_ new: SyncState) {
        let recovered = new.reachesMac && speechClock.moment.reachableSince == nil
        let stale = !speechClock.moment.hearsOthers
        if new.status != state.status { statusChanged(new.status) }
        state = new
        followLasting()
        followCatchUp()
        speechClock.follow(new)
        guard recovered else { return }
        // 近况断过：本机的话先传上去就算连上了，断开前的数这时还没换，拉完再写
        if stale { catchUp.start() }
        beginSyncNow()
    }

    func resolve(_ resolution: SyncResolution) async throws {
        try await engine?.resolve(resolution)
    }

    /// Mac 不收推送，别的设备写来的东西只靠它；手机有推送，它是推送之外让在等的东西更快、更稳地到。已经在拉就不重开。
    /// 节奏与拉取不在主线程上：主线程忙（排版、重读）时拉取不跟着晚，只有等待理由变了才回主线程算一次节奏。
    func startPolling() {
        guard engine != nil, polling == nil else { return }
        let waiting = pollingCondition()
        let poller = SyncPoller(timing: timing)
        polling = Task {
            await poller.run(while: waiting) { await self.pull() }
        }
    }

    func stopPolling() {
        polling?.cancel()
        polling = nil
    }

    @concurrent func pull() async {
        _ = try? await engine?.syncNow()
    }

    func pollingCondition() -> AsyncStream<SyncPoller.Cadence?> {
        AsyncStream { continuation in
            let task = Task { [weak self] in
                guard let self else { return }
                var last: Polling?
                for await polling in Observations({ Polling(cadence: self.cadence(), since: self.speechClock.moment.reachableSince) })
                where last != polling && (last?.cadence != polling.cadence || polling.since != nil) {
                    last = polling
                    continuation.yield(polling.cadence)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private struct Polling: Equatable {
        var cadence: SyncPoller.Cadence?
        var since: Date?
    }

    func syncNow() async {
        guard engine != nil else { return }
        await beginSyncNow().value
    }

    @discardableResult
    private func beginSyncNow() -> Task<Void, Never> {
        let (settled, settle) = AsyncStream<Void>.makeStream()
        pulls += 1
        followCatchUp()
        Task { @concurrent in
            await self.pull()
            settle.finish()
            await self.pulled()
        }
        let deadline = Task { [timing] in
            try? await timing.sleep(Self.syncWaitLimit)
            settle.finish()
        }
        syncNowWaits += 1
        return Task {
            for await _ in settled {}
            deadline.cancel()
            syncNowWaits -= 1
        }
    }

    static let syncWaitLimit = Duration.seconds(5)

    private func pulled() {
        pulls -= 1
        followCatchUp()
    }

    /// 拉取写完库才返回、引擎写完库才落下 `catchingUp`：此刻数到的号不小于这次追赶的每一次提交。
    private func followCatchUp() {
        let now = pulls > 0 || state.catchingUp
        if catching, !now { caughtUp = store.commits }
        catching = now
    }

    private func followLasting() {
        catchUp.follow(isCatchingUp)
        round.follow(state.busy)
    }

    var isCatchingUp: Bool { isSyncingNow || state.catchingUp }

    var knowsSyncedFacts: Bool {
        switch state.status {
        case .unavailable, .noAccount, .accountRestricted: true
        default: state.reconciled
        }
    }

    func isCatchingUp(on host: String?) -> Bool {
        isCatchingUp && remote(host)
    }

    /// 交来的变化（新反映的最早一次提交 `Observed.commit`）是不是追赶同步带回来的，不在眼前时发生的事：追赶还没结束，或它不晚于追赶结束时。
    /// 只看提交号，不看交到时追赶还在不在：交到常比追赶结束晚几跳，`isCatchingUp` 那时已落下。
    /// 追赶以拉取真的返回为准：有一次拉取一直不返回，这段时间别的设备来的变化都按追赶算、头像不"欸？"。整次拉取没有总时限，
    /// 兜住它的只有 CloudKit 每个请求的空闲超时（`RequestLimits.request` 没有新数据就失败、这次拉取随之返回）；数据一直在来、一页接一页时不限总用时。
    func fromCatchUp(_ commit: Int, on host: String?) -> Bool {
        remote(host) && (catching || commit <= caughtUp)
    }

    private func remote(_ host: String?) -> Bool { localHost == nil || host != localHost }

    var showsCatchingUp: Bool { catchUp.value }
    func showsCatchingUp(on host: String?) -> Bool { catchUp.value && isCatchingUp(on: host) }

    var reachesHost: Bool {
        #if os(iOS)
        speechClock.moment.reachableSince != nil
        #else
        true
        #endif
    }

    #if os(iOS)
    var macAlert: SyncSummary? {
        state.reachesMac ? nil : SyncSummary(state.status)
    }
    #endif

    enum FileWait { case turn, offline, notSyncing }

    /// 在等的附件（`FileTransfer.waiting`）此刻在等什么
    var fileWait: FileWait { canSyncNow ? state.status == .offline ? .offline : .turn : .notSyncing }

    var canSyncNow: Bool {
        guard engine != nil else { return false }
        switch state.status {
        case .needsDecision, .outdated, .noAccount, .accountRestricted: return false
        default: return true
        }
    }

    func fetchFile(_ key: String, _ urgency: FileUrgency, waits: Bool) async throws -> URL {
        if engine == nil, fileTransfers[key] == nil { fileTransfers[key] = .waiting }
        return try await engine.fetchFile(key, urgency, waits: waits)
    }

    /// 下载到几成；还没开始是 nil
    func progress(of key: String?) -> Double? {
        if let key, case .downloading(let fraction) = fileTransfers[key] { fraction } else { nil }
    }

    func retryFile(_ key: String) {
        guard case .failed = fileTransfers[key] else { return }
        fileTransfers[key] = nil
        engine?.retryFile(key)
    }
}

nonisolated extension FileTransfer {
    fileprivate var fetching: Bool {
        switch self {
        case .waiting, .downloading: true
        case .uploading, .failed: false
        }
    }
}

nonisolated extension SyncState {
    /// 本机说的话传得出去
    var reachesMac: Bool {
        switch status {
        case .starting, .idle: true
        case .failed: !issues.contains(where: \.stopsSpeech)
        default: false
        }
    }

    /// 收得到别的设备写的。整个请求不成的那一条拉成一次就消，还在就是没拉成；只有某条没传上、空间满时拉取照常
    var hearsOthers: Bool {
        switch status {
        case .starting, .idle: true
        case .failed, .quotaExceeded: !issues.contains { $0.kind == .request }
        default: false
        }
    }
}

nonisolated extension SyncIssue {
    /// 服务器拒收的、缺文件的那一条跳过，别的接着传；读不出本机这一条时整批停下。被拒的就是一句话时，那句确实没发出
    fileprivate var stopsSpeech: Bool {
        switch kind {
        case .request: true
        case .upload: problem == .local || [Table.cueMessages, .deliveryRequests].map(\.rawValue).contains(recordType)
        case .incoming: false
        }
    }
}

@Observable
private final class Lasting {
    private(set) var value = false
    @ObservationIgnored private var clock: Task<Void, Never>?

    func follow(_ active: Bool) {
        guard active else {
            clock?.cancel()
            clock = nil
            if value { value = false }
            return
        }
        guard !value, clock == nil else { return }
        clock = Task {
            guard (try? await Task.sleep(for: Pending.delay)) != nil else { return }
            start()
        }
    }

    func start() {
        clock?.cancel()
        clock = nil
        value = true
    }
}
