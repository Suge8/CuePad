import Foundation
import Observation
import CueStore
import CueSync
import os
#if os(macOS)
import AppKit
import CueBridge
#else
import UIKit
#endif

@Observable
final class AppServices {
    static var feedback: URL {
        var link = URLComponents(string: "https://github.com/Suge8/CuePad/issues/new")!
        let system = ProcessInfo.processInfo.operatingSystemVersionString
        link.queryItems = [URLQueryItem(name: "body", value: "\n\n---\nCuePad \(version)\n\(MainThreadWatch.device)\n\(system)")]
        return link.url!
    }

    static let version: String = {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?")（\(info?["CFBundleVersion"] as? String ?? "?")）"
    }()
    nonisolated static let log = Logger(subsystem: AppIdentity.id, category: "services")

    let store: CueStore
    #if os(macOS)
    let bridge: Bridge
    let cue: CueService
    let lines: LineWriter
    @ObservationIgnored let recovery: Recovery
    /// 开预览的隧道口（手机远看的入口）
    @ObservationIgnored var openLiveTunnel = LiveTunnel.Server.open
    #endif

    let settings: AppSettings
    private(set) var startupIssues: [StartupIssue] = []

    @ObservationIgnored let location: LibraryLocation
    @ObservationIgnored let exchange: ExchangeDirectory
    /// 在跑的步最近向 Mac 取回的详情（`fetchStep`）
    @ObservationIgnored let fetchedSteps = {
        let cache = NSCache<NSString, FetchedStep>()
        cache.totalCostLimit = 8 << 20
        return cache
    }()
    let diagnostics: Diagnostics

    enum SyncSource {
        case iCloud
        case custom(any SyncControlling)
        case built((CueStore) -> any SyncControlling, relay: URL? = nil)
    }

    @ObservationIgnored let sync: (any SyncControlling)?
    @ObservationIgnored let relay: Relay?
    @ObservationIgnored let sendOrder = SendOrder()
    @ObservationIgnored lazy var voice = VoiceService(services: self, signaling: relay)
    @ObservationIgnored lazy var liveSignaling: (any VoiceSignaling)? = relay
    @ObservationIgnored let liveEvents = AsyncStream<VoiceRelayEvent>.makeStream()
    #if os(iOS)
    @ObservationIgnored private(set) lazy var liveRemote = LiveRemote(
        store: store, settings: settings, cloud: { [weak self] in self?.syncing.state.status ?? .idle }, online: { [weak self] in self?.online ?? true }
    ) { [weak self] in
        self?.liveSignaling
    }
    #endif
    @ObservationIgnored private(set) lazy var syncing = SyncDriver(
        engine: sync, status: syncStart, store: store, timing: timing, speechClock: speechClock, localHost: speechClock.moment.localHost, tasks: tasks,
        cadence: { [weak self] in self?.pollingCadence },
        statusChanged: { [weak self] in self?.syncStatusChanged(to: $0) },
        report: { [weak self] in self?.reportIssue($0) })
    @ObservationIgnored private let syncStart: SyncStatus
    @ObservationIgnored private(set) lazy var thumbs = Thumbs(store: store)
    @ObservationIgnored private(set) lazy var snapshots = SnapshotPublisher(store: store, directory: exchange.snapshots) { [weak self] digest, first, resend in
        guard let self else { throw CancellationError() }
        return try await present(digest, first: first, resend: resend)
    }
    @ObservationIgnored private(set) lazy var captures = CaptureIngest(store: store, directory: exchange.capture) { [weak self] in self?.reportIssue($0) }
    #if os(iOS)
    private(set) var sessionAlert: SessionAlert?
    #endif
    let speechClock: SpeechClock
    @ObservationIgnored let timing: Timing
    let sessionFeed: SessionFeed
    var cueFeed: CueFeed { sessionFeed.cueFeed }
    @ObservationIgnored private(set) lazy var stage = ChangeStage(settings: settings)
    let accountQuotas = AccountQuotas()

    var pendingDeepLink: DeepLink?

    @ObservationIgnored let tasks: Followers
    /// 此刻对整个资料库在做的那一件（`exclusively`）
    var libraryWork: LibraryWork?
    var hasOpenDeliveries = false
    /// 有没有网（`NetworkReturns.online`，`followNetwork` 跟着）：Mac 没网时中转连不上也不按节奏拉（`SyncPoller.Cadence.mac`）；
    /// 手机远看照它说问不到 Mac 的原因（`LiveRemote.unreached`）
    var online = true
    @ObservationIgnored let viewer: ViewerKeeper
    @ObservationIgnored var backgroundFlushes: [UUID: @MainActor () async -> Void] = [:]

    @ObservationIgnored weak var alerts: AlertCenter?

    #if os(iOS)
    @ObservationIgnored let pasteboard: UIPasteboard
    @ObservationIgnored let device: String?
    /// 隔离实例默认不开，避免遗留活动唤醒测试宿主；验收用 `-CuePadLiveActivity YES`。
    @ObservationIgnored private(set) var cueActivity: CueLiveActivity?
    #endif

    #if os(macOS)
    let agents: AgentIntegrations
    let commandLineTool: CommandLineToolInstaller
    let updates: UpdateService
    @ObservationIgnored var windowShell: MainShellWindow?

    @ObservationIgnored let paths: AgentPaths
    @ObservationIgnored let runtimes: [AgentKind: any AgentRuntime]
    @ObservationIgnored let pasteboard: NSPasteboard
    @ObservationIgnored let historyStore: HistoryPersistence
    /// 会话文件有新写的，该再记一次用量了
    @ObservationIgnored let tokensDue = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    @ObservationIgnored lazy var indexers: [AgentKind: HistoryIndexer] = Dictionary(uniqueKeysWithValues: AgentKind.allCases.compactMap { agent in
        HistoryIndexer(agent: agent, paths: paths, transcriptWindow: Chat.transcriptWindow, files: store.files) { [weak self] file in
            await self?.loadHistoryStart(for: file)
        }.map { (agent, $0) }
    })
    @ObservationIgnored let hotkeyBackend: any HotkeyBackend
    @ObservationIgnored var hotkeys: [GlobalHotkey] = []
    @ObservationIgnored let hostID: String
    @ObservationIgnored let workspaces: Workspaces
    @ObservationIgnored let deviceLogs: URL
    @ObservationIgnored let wakeNotifications: NotificationCenter
    @ObservationIgnored let stateRecorder: StateRecorder
    @ObservationIgnored let presence: MacPresenceKeeper
    @ObservationIgnored let macAgents: MacAgentsRecorder
    @ObservationIgnored let library: AgentLibraryFiles
    @ObservationIgnored let folders: FolderKeeper
    @ObservationIgnored lazy var executor = MacExecutor(
        store: store, bridge: bridge, runtimes: runtimes, indexers: indexers, hostID: hostID, workspaces: workspaces, recorder: stateRecorder, library: library, folders: folders,
        brief: SessionBrief(cuepad: commandLineTool.helper), fetchFile: { [sync] key in try await sync.fetchFile(key) },
        refreshQuota: { [weak self] in await self?.refreshQuota(.manual) },
        logIn: { [weak self] in try await self?.logIn($0) ?? .failed(ShownText("这台 Mac 上的 CuePad 正在退出")) },
        reportIssue: { [weak self] in self?.reportIssue($0) })

    @ObservationIgnored lazy var hotkey = GlobalHotkey(
        label: String(localized: "显示或隐藏 CuePad"), slot: .main, settings: settings, backend: hotkeyBackend
    ) { [weak self] in self?.windowShell?.toggleFromHotkey() }
    #endif

    /// 后台某块没起来或停了：`text` 是给人看的那句（停了什么、你会碰到什么），`detail` 是原始错误，只在诊断里展开。
    /// `stopsWork` 的是你在等它干活的那几块（Cue 值班、执行手机发来的话、会话状态）：除了诊断，还在提示里说一次（`Workspace.followStoppedWork`）。
    /// `restart`：停下的那一块能原样再起（`follow(stopping:restartable:)`），提示与诊断里给"重试"，不叫你重开整个 App。
    nonisolated struct StartupIssue: Equatable, Identifiable {
        let id = UUID()
        let text: String
        let detail: String?
        var stopsWork = false
        var restart: (@MainActor @Sendable () -> Void)?

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }

        init(_ text: String, detail: String? = nil, stopsWork: Bool = false) {
            (self.text, self.detail, self.stopsWork) = (text, detail, stopsWork)
        }

        init(_ text: String, _ error: any Error, stopsWork: Bool = false) {
            self.init(text, detail: String(describing: error), stopsWork: stopsWork)
        }
    }

    #if os(macOS)
    init(location: LibraryLocation, defaults: UserDefaults, sync: SyncSource, mac: MacDependencies) throws {
        let store = try CueStore(location: location, timing: mac.timing, host: mac.hostID)
        try Self.launch(store, on: mac.hostID, bridge: mac.bridge)
        self.store = store
        settings = AppSettings(defaults: defaults, soundsByDefault: location.touchesRealWorld)
        store.remote.allow(settings.remoteControl)
        self.location = location
        exchange = try location.exchange()
        diagnostics = Diagnostics(directory: location.directory.appending(path: "Diagnostics", directoryHint: .isDirectory))
        let (engine, status) = Self.makeSync(sync, store: store, location: location)
        self.sync = engine
        relay = Self.makeRelay(sync, engine, device: mac.hostID)
        speechClock = SpeechClock(localHost: mac.hostID, sync: engine.map { _ in SyncState(status: status, issues: []) }, alwaysReachable: DebugHooks.alwaysReachable, timing: mac.timing)
        let tasks = Followers()
        self.tasks = tasks
        syncStart = status
        sessionFeed = try SessionFeed(store: store, widget: false, at: speechClock.moment)
        timing = mac.timing
        hostID = mac.hostID
        workspaces = mac.workspaces
        deviceLogs = try location.deviceLogs()
        wakeNotifications = mac.wakeNotifications
        stateRecorder = StateRecorder(store: store, hostID: mac.hostID, timing: mac.timing)
        presence = MacPresenceKeeper(store: store, sync: self.sync, host: mac.hostID)
        viewer = ViewerKeeper(store: store, sync: self.sync, device: mac.hostID)
        bridge = mac.bridge
        pasteboard = mac.pasteboard
        hotkeyBackend = mac.hotkeys
        paths = mac.paths
        runtimes = mac.runtimes(store)
        agents = mac.agents
        macAgents = MacAgentsRecorder(store: store, host: mac.hostID, agents: agents, runtimes: runtimes)
        let trash = location.touchesRealWorld ? nil : AgentLibraryFiles.trash(into: location.directory.appending(path: "Trash", directoryHint: .isDirectory))
        library = AgentLibraryFiles(store: store, host: mac.hostID, access: agents.integration.fileAccess, trash: trash)
        folders = FolderKeeper(store: store, host: mac.hostID)
        commandLineTool = mac.commandLineTool
        updates = UpdateService(updater: mac.updater, bridge: mac.bridge, runtimes: runtimes, defaults: defaults)
        historyStore = HistoryPersistence(storage: store, host: mac.hostID)
        cue = CueService(
            recorder: stateRecorder, runtimes: runtimes, sync: self.sync, library: location.directory,
            piAgentDirectory: mac.paths.pi.agentDirectory, dependencies: mac.cue)
        lines = LineWriter(setup: cue.setup, settings: settings, ask: mac.cue.ask)
        recovery = Recovery(setup: cue.setup, ask: mac.cue.ask) { [cue] in cue.keeper }
    }
    #else
    init(
        location: LibraryLocation, defaults: UserDefaults, sync: SyncSource, pasteboard: UIPasteboard = .general, timing: Timing = .system
    ) throws {
        let store = try CueStore(location: location, timing: timing)
        self.store = store
        settings = AppSettings(defaults: defaults, soundsByDefault: location.touchesRealWorld)
        self.location = location
        exchange = try location.exchange()
        diagnostics = Diagnostics(directory: location.directory.appending(path: "Diagnostics", directoryHint: .isDirectory))
        let (engine, status) = Self.makeSync(sync, store: store, location: location)
        self.sync = engine
        let device = UIDevice.current.identifierForVendor?.uuidString
        self.device = device
        relay = Self.makeRelay(sync, engine, device: device)
        speechClock = SpeechClock(localHost: nil, sync: engine.map { _ in SyncState(status: status, issues: []) }, alwaysReachable: DebugHooks.alwaysReachable, timing: timing)
        let tasks = Followers()
        self.tasks = tasks
        syncStart = status
        sessionFeed = try SessionFeed(store: store, widget: true, at: speechClock.moment)
        self.timing = timing
        self.pasteboard = pasteboard
        let activitySync: (any SyncControlling)? = if case .iCloud = sync, location.touchesRealWorld { self.sync } else { nil }
        viewer = ViewerKeeper(store: store, sync: self.sync, device: device)
        if location.touchesRealWorld || DebugHooks.liveActivity {
            cueActivity = CueLiveActivity(
                store: store, sync: activitySync, device: device, diagnostics: diagnostics, remoteKnown: { [weak self] in self?.knowsActivityState == true }
            ) { [weak self] in
                guard let self else { return nil }
                return try self.activityState(try self.store.snapshot { store in try store.asLastHeard { try CueDigest.read(from: store) } }.value)
            }
        }
    }
    #endif

    #if os(iOS)
    func post(_ alert: SessionAlert) { sessionAlert = alert }
    #endif

    /// 他此刻看得见界面。看不见时变化不放动效，也不补放。
    var watched: Bool {
        #if os(macOS)
        !viewer.covered
        #else
        UIApplication.shared.applicationState == .active
        #endif
    }

    /// 一条提示在这台设备上怎么到你：归它的那个开关关着就整条不到（横幅、声音都没有）；开着的按 `CueStore.reach`。
    func reach(_ subject: AlertSubject) async -> AlertPush? {
        do {
            #if os(macOS)
            guard settings.alerts[subject.kind] else { return nil }
            #else
            guard try await !store.pushAlertsMuted().contains(subject.kind.toggle) else { return nil }
            #endif
            return try await store.reach(subject)
        } catch {
            Self.log.error("没能读出这条提示到不到你，照常提示：\(error.localizedDescription, privacy: .public)")
            return .alert(subject.kind)
        }
    }

    func resolveSync(_ resolution: SyncResolution) async throws {
        try await exclusively(.resolving) {
            #if os(iOS)
            await cueActivity?.invalidate(reason: "resolveSync").value
            #endif
            try await settle(resolution)
        }
    }

    /// 定了怎么接着。换过账号的，门铃可能还在上一个账号的房间里：停着时取不到密钥，那时的核对随停下作废，所以定完重新入房。
    func settle(_ resolution: SyncResolution) async throws {
        try await syncing.resolve(resolution)
        if let relay { Task { await relay.reconnect() } }
    }

    func reportIssue(_ issue: StartupIssue) {
        Self.log.error("\(issue.text, privacy: .public)：\(issue.detail ?? "", privacy: .public)")
        startupIssues.append(issue)
    }

    /// 再起停下的那一块：这一条先拿掉，再停就另报一条。
    func restart(_ issue: StartupIssue) {
        guard let restart = issue.restart, startupIssues.contains(issue) else { return }
        startupIssues.removeAll { $0 == issue }
        restart()
    }
}
