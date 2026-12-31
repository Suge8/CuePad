#if DEBUG
import CueStore
import CueSync
import Foundation
import SQLite3
import Synchronization

extension DebugScene {
    /// `-CuePadSync stalled`：装上拉取永不返回的同步替身（隔离库本来没有同步），核对下拉刷新的圈有时限、界面不跟着卡。
    /// `-CuePadSync arrive`：像隔了一阵没打开的手机，启动后的第一次拉取带回别的设备写下的 Cue 的话，分几页陆续到（`ArrivingSync`）；
    ///   要拉长对的那一段（配 `-CuePadCueFlow` 看对的期间自己发出一句），临时把 `ArrivingSync.pageGap` 调大再录。
    /// `-CuePadSync offline`：一开始连不上 iCloud，`-CuePadOfflineSeconds`（默认 6）秒后恢复；配 `-CuePadDemoMac YES` 与
    /// `-CuePadSpeech send` 录"断网时说 → 同步不通 → 恢复 → 送达"（演示 Mac 断网时不接手）。
    /// `-CuePadSync outdated`：真实的同步代码连内存里的 iCloud 替身，替身里的最低对端版本高于这台（`CloudSync.simulated`）：
    /// 同步停下、提示更新，本机照记、改动不上传（替身收下的条数记在日志的 sync 类别里）。
    /// `-CuePadSync unreachable`：真实的同步代码连一个断了网的 iCloud 替身（`CloudSync.unreachable`，拉取、上传、订阅都失败成 -1009，上传的包在
    /// `partialFailure` 里）：看断网时同步那一行与（iOS）通知那一行怎么说。
    /// `-CuePadSync simulated`：同一个替身，门槛就是这台：照常同步，写下的记录传上替身（说的话到了服务器，还是发送中，配 `-CuePadSpeech trips`）。
    /// `-CuePadSync <noAccount|decide|failed|restricted|conflicts>`：装上报这个状态的替身，设置里 iCloud 同步那一行、
    /// 要你决定的两个选择、立即同步与 Mac 工具栏的同步提示都按有同步时的样子出现；`failed` 带三条没能同步的记录（第三条是收到后没能落库的），`conflicts` 在演示库里造一份冲突副本。
    /// `-CuePadSync quota`：iCloud 空间满；`refused`：只有一张灵感被服务器拒收，别的照传。
    /// 这些替身都当已和 iCloud 对过。
    /// `-CuePadSync idle`：只报已同步的替身，什么都不传：拍宣传图用，排着队的话底下不挂“没有在同步”那一行（隔离库本来没有同步）。
    /// 不用 `simulated`：它把同步记账写进库，替身云每次启动是新的，同一个库再起一次就成了“iCloud 数据被重置，等你决定”。
    /// `-CuePadSync blips`：已同步，之后像一句句传上去那样反复报一小段同步中（`BlipSync`），看设置里同步那一行闪不闪；
    /// `-CuePadSync catchup`：反复像回到前台那样对一遍（长短各一次），看页头、空态的"正在同步"怎么进出；
    /// `-CuePadSync refetch`：升级后补拉的那一遍，一直在追赶、几成一批批往上涨（约半分钟走完再从头来），看"正在同步"后面的百分比；
    /// `-CuePadSync flaky`：反复连不上 iCloud 又恢复（长短各一次），看同步到不了 Mac 的提醒点怎么进出。
    /// `-CuePadSync newmac`：换新 Mac 的第一遍同步，先报同步中、还没对过，`-CuePadReconcileSeconds`（默认 8）秒后带回 Cue 在「Mac Studio」上运行、
    /// 那台醒着，才报对过（`NewMacSync`）；秒数给得比实例活得久（如 3600）就一直在等。
    static var syncSource: AppServices.SyncSource {
        #if os(iOS)
        if args.quotaOpts.fails && args.sync == nil { return .custom(StandInSync()) }
        #endif
        let issues = [
            SyncIssue(
                kind: .upload, recordType: Table.cards.rawValue, recordName: "A1B2", problem: .refused,
                detail: String(localized: "未能完成操作。（CKErrorDomain错误15。）（<CKError 0x6000: \"Server Rejected Request\" (15/2000); server message = \"Internal server error\">）", table: "Demo")),
            SyncIssue(kind: .request, problem: .local, detail: String(localized: "资料库读写出错：database is locked（SQLite: database is locked [UPDATE syncState SET value = ?]）", table: "Demo")),
            SyncIssue(kind: .incoming, recordType: Table.cards.rawValue, recordName: "C3D4", problem: .local),
        ]
        if args.sync == nil, args.fileArrives > 0 || args.inspirationOpts.arrival > 0 {
            return .custom(StandInSync())
        }
        return switch args.sync {
        case "stalled": .custom(StandInSync(stalls: true))
        case "conflicts", "idle": .custom(StandInSync())
        case "noAccount": .custom(StandInSync(.noAccount))
        case "decide": .custom(StandInSync(.needsDecision(.accountSwitched)))
        case "erased": .custom(StandInSync(.needsDecision(.cloudDataReset)))
        case "outdated": .built { CloudSync.simulated(store: $0, peerFloor: CueStore.supportedSchemaVersions.upperBound + 1) }
        case "unreachable": .built { CloudSync.unreachable(store: $0) }
        case "simulated": .built { CloudSync.simulated(store: $0, peerFloor: CueStore.peerFloor) }
        case "failed": .custom(StandInSync(.failed, issues: issues))
        case "refused": .custom(StandInSync(.failed, issues: Array(issues.prefix(1))))
        case "quota": .custom(StandInSync(.quotaExceeded))
        case "restricted": .custom(StandInSync(.accountRestricted))
        case "fullquota": .custom(StandInSync(filesOverQuota: true))
        case "offline": .custom(OfflineSync(seconds: args.offlineSeconds ?? 6))
        case "arrive": .custom(ArrivingSync())
        case "blips": .custom(BlipSync(.upload))
        case "catchup": .custom(BlipSync(.catchup))
        case "refetch": .custom(RefetchSync())
        case "flaky": .custom(BlipSync(.offline))
        case "newmac": .custom(NewMacSync(seconds: args.reconcileSeconds ?? 8))
        default: .iCloud
        }
    }

    protocol StandInSyncing: SyncControlling {}

    /// 演示里“还在路上”的文件由种数据的那段自己放进本机，替身在这里等它（`fetchFile`）
    nonisolated static let arriving = Mutex<AttachmentFiles?>(nil)
    nonisolated static let transfers = AsyncStream<[String: FileTransfer]>.makeStream(bufferingPolicy: .bufferingNewest(1))

    nonisolated final class OfflineSync: StandInSyncing {
        let seconds: Double
        init(seconds: Double) { self.seconds = seconds }
        var stateUpdates: AsyncStream<SyncState> {
            AsyncStream { [seconds] continuation in
                continuation.yield(SyncState(status: .offline, issues: []))
                let task = Task {
                    await Task.wait(for: .seconds(seconds))
                    continuation.yield(SyncState(status: .idle, issues: [], reconciled: true))
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
    }

    nonisolated final class RefetchSync: StandInSyncing {
        static let batches = 40
        static let perBatch = Duration.milliseconds(700)

        var stateUpdates: AsyncStream<SyncState> {
            AsyncStream { continuation in
                let task = Task {
                    while !Task.isCancelled {
                        continuation.yield(SyncState(status: .idle, busy: true, issues: [], catchingUp: true))
                        await Task.wait(for: .seconds(3))
                        for batch in 0..<Self.batches {
                            continuation.yield(SyncState(status: .idle, busy: true, issues: [], catchingUp: true, catchUpProgress: Double(batch) / Double(Self.batches)))
                            await Task.wait(for: Self.perBatch)
                        }
                        continuation.yield(SyncState(status: .idle, issues: [], reconciled: true))
                        await Task.wait(for: .seconds(2))
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
    }

    nonisolated final class BlipSync: StandInSyncing {
        enum Kind { case upload, catchup, offline }
        let blips: [Duration]
        let gap: Duration
        let busy: SyncState

        init(_ kind: Kind) {
            switch kind {
            case .upload:
                blips = [.milliseconds(300), .milliseconds(250), .milliseconds(350), .milliseconds(1500)]
                gap = .milliseconds(1200)
            case .catchup, .offline:
                blips = [.milliseconds(1500), .milliseconds(250)]
                gap = .milliseconds(2500)
            }
            busy = kind == .offline
                ? SyncState(status: .offline, issues: [], reconciled: true)
                : SyncState(status: .idle, busy: true, issues: [], catchingUp: kind == .catchup, reconciled: true)
        }

        var stateUpdates: AsyncStream<SyncState> {
            AsyncStream { continuation in
                let idle = SyncState(status: .idle, issues: [], reconciled: true)
                continuation.yield(idle)
                let task = Task { [blips, gap, busy] in
                    while !Task.isCancelled {
                        for blip in blips {
                            await Task.wait(for: gap)
                            continuation.yield(busy)
                            await Task.wait(for: blip)
                            continuation.yield(idle)
                        }
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
    }

    nonisolated final class ArrivingSync: StandInSyncing {
        static let pages = 3
        static let perPage = 6
        static let pageGap = Duration.milliseconds(450)
        private let first = Mutex<Task<Void, Never>?>(nil)

        var stateUpdates: AsyncStream<SyncState> { AsyncStream { $0.yield(SyncState(status: .idle, issues: [], reconciled: true)) } }
        @discardableResult func syncNow() async throws -> SyncPullResult {
            let (task, started) = first.withLock { task in
                if let task { return (task, false) }
                let made = Task { await Self.arrive() }
                task = made
                return (made, true)
            }
            await task.value
            return started ? .newData : .noData
        }

        private static func arrive() async {
            guard let store = await standInLibrary() else { return }
            let lines = [
                (CueAuthor.note, String(localized: "看了圆桌：重连的人拿到了新的加入时间，乱序就是从这来的", table: "Demo")),
                (.note, String(localized: "让 atlas 改成按首次加入时间排序，正在跑 scheduler 的测试", table: "Demo")),
                (.cue, String(localized: "排序改好了，scheduler 的 42 个测试都过了。接下来补 3 个重连用例。", table: "Demo")),
                (.note, String(localized: "补了「6 人同时重连顺序不变」，在跑", table: "Demo")),
                (.note, String(localized: "CuePad 导入旧数据的会话又出错了：prompt 太长，等你回来再拆", table: "Demo")),
                (.cue, String(localized: "重连用例都过了，预发也部署好了，截图放在任务上。要推送到 origin/main 吗？", table: "Demo")),
            ]
            await running("第一次拉取带回的话") {
                for page in 0..<pages {
                    await Task.wait(for: pageGap)
                    for index in 0..<perPage {
                        let (author, text) = lines[(page * perPage + index) % lines.count]
                        _ = try await store.addCueMessage(author, text: text)
                    }
                }
            }
        }
    }

    private static let library = AsyncStream<CueStore>.makeStream(bufferingPolicy: .bufferingNewest(1))

    private static func standInLibrary() async -> CueStore? {
        var stores = library.stream.makeAsyncIterator()
        return await stores.next()
    }

    nonisolated final class NewMacSync: StandInSyncing {
        let seconds: Double
        init(seconds: Double) { self.seconds = seconds }
        var stateUpdates: AsyncStream<SyncState> {
            AsyncStream { [seconds] continuation in
                continuation.yield(SyncState(status: .idle, busy: true, issues: [], reconciled: false))
                let task = Task {
                    guard let store = await standInLibrary(), await Task.wait(for: .seconds(seconds)) else { return }
                    await running("换新 Mac 的第一遍拉取") {
                        _ = try await store.recordMacAgents(host: "demo-mac", name: "Mac Studio", [MacAgent(kind: .pi, model: nil, models: [])])
                        _ = try await store.recordMacPresence(host: "demo-mac", bootID: demoBoot) { true }
                        _ = try await store.updateCueProfile { profile in
                            profile.hostID = "demo-mac"
                            profile.enabledAt = .now
                        }
                    }
                    continuation.yield(SyncState(status: .idle, issues: [], reconciled: true))
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
    }

    nonisolated final class StandInSync: StandInSyncing {
        let state: SyncState
        let stalls: Bool
        init(_ status: SyncStatus = .idle, issues: [SyncIssue] = [], stalls: Bool = false, filesOverQuota: Bool = false) {
            (state, self.stalls) = (SyncState(status: status, issues: issues, reconciled: true, filesOverQuota: filesOverQuota), stalls)
        }
        var stateUpdates: AsyncStream<SyncState> { AsyncStream { [state] in $0.yield(state) } }
        @discardableResult func syncNow() async throws -> SyncPullResult {
            if stalls { try await Task.sleep(for: .seconds(86_400)) }
            return state.status == .idle ? .noData : .incomplete
        }
    }

    static func presetSync(_ services: AppServices) async {
        switch args.sync {
        case "arrive", "newmac": library.continuation.yield(services.store)
        case "conflicts": await seedConflict(services)
        default: break
        }
    }

    private static func seedConflict(_ services: AppServices) async {
        await running("冲突副本") {
            let store = services.store
            var original: Card?
            for project in try await store.projects() where original == nil {
                original = try await store.cards(in: project.id).first
            }
            guard let original else { return }
            let copy = try await store.createCard(in: original.projectID, body: original.body + "\n" + String(localized: "另一台设备上补了一句", table: "Demo"))
            guard markConflict(copy: copy.id, of: original.id, database: services.location.databaseURL) else { throw Unmet("冲突副本没能标进库文件") }
        }
    }

    private static func markConflict(copy: UUID, of original: UUID, database: URL) -> Bool {
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open(database.path, &handle) == SQLITE_OK else { return false }
        let sql = "UPDATE cards SET conflictOf = '\(original.uuidString.lowercased())' WHERE id = '\(copy.uuidString.lowercased())'"
        return sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK
    }
}

nonisolated extension DebugScene.StandInSyncing {
    func start() async {}
    func stop() async {}
    @discardableResult func syncNow() async throws -> SyncPullResult { .incomplete }
    func send(recordNames: Set<String>) async -> Bool { true }
    func push() async {}
    func activated() async {}
    func resolve(_ resolution: SyncResolution) async throws {}
    func eraseEverything() async throws {}
    var fileTransfers: AsyncStream<[String: FileTransfer]> { DebugScene.transfers.stream }
    func fetchFile(_ key: String, _ urgency: FileUrgency, waits: Bool) async throws -> URL {
        while true {
            if let url = DebugScene.arriving.withLock({ $0 })?.fileURL(for: key) { return url }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
    func retryFile(_ key: String) {}
}
#endif
