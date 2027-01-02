import CueStore
import Foundation
import Observation
import SwiftUI

@Observable
final class Workspace {
    let services: AppServices
    var navigation: Navigation {
        didSet {
            facets()
            MainThreadWatch.shared.page(navigation.trail)
            if case .wide(let now) = navigation, case .wide(let was) = oldValue { settle(from: was, to: now) }
            #if os(iOS)
            keepLivePreviews()
            #endif
            if let liveFill, !showsLivePreview(liveFill.session) { endLiveFill() }
        }
    }
    /// 从 `navigation` 单记一份，换了才写：看板的每张卡、藏着的每一页都读它，现算的话切一次页它们全跟着重算
    private(set) var layout: Layout
    /// 同上，眼前那一页、手机在哪一格、侧栏开没开、每格那一摞：推入一页只叫醒那一摞与看眼前那一页的，别的格与藏着的侧栏不动
    private(set) var mainRoute: Route
    private(set) var narrowTab = NarrowTab.cue
    private(set) var narrowSidebar = false
    private(set) var ideaDock: IdeaDock?
    private let narrowStacks = Cells<NarrowTab, [Route]>()
    /// 上一次宽窄互换时两边各是什么样：哪一边都装不下另一边的全部（宽屏一排里页与会话同屏、几条灵感、预览；窄屏每格各一摞），
    /// 原样换回去时照它摆回，不从这一边重新推；这一边动过导航就不认了。
    @ObservationIgnored var layoutPair: (narrow: NarrowNavigation, wide: WideNavigation, overlay: Overlay?)?
    var projectForm: ProjectFormRequest?
    let line = LineAsking()
    /// 刚在墙上点开的文件夹（`FolderPage.deal`）。
    @ObservationIgnored var unpacking: UUID?
    let stacking = FolderStacking()
    var cueFocusPending = false
    var chatStep: ChatStepRequest?
    let cue: CueWatch
    let lineup = Lineup()
    var parking: Parking?
    private(set) var catalog: ProjectCatalog?
    var isLibraryReady: Bool { catalog != nil }
    /// 预热开始了（`Prewarm` 置真，之后不回）：各容器把藏着的页挂上、读好，第一次打开不现建。
    var prewarmed = false
    private(set) var catalogFailure: String?
    private(set) var catalogAttempt = 0
    @ObservationIgnored private var catalogStart: Snapshot<ProjectCatalog>?
    #if os(macOS)
    let pages = MacPages()
    let presses = CardPresses()
    let sessionProjects: SessionProjects
    #endif
    /// 宽屏盖在页那一块上的（点开的灵感、规则文件；页不在这一排时盖在最左那块上）。底下那块换了、这条灵感自己成了一块，就收（`settle`）。
    var overlay: Overlay? {
        didSet {
            #if os(macOS)
            if case .card(let id)? = overlay { presses.present(id) }
            #endif
        }
    }

    /// 刚走掉、落定前照旧画着的块（`PaneRow`），落定后撤掉：从这一排右头走掉的（它右边没有留下来的）滑出去；
    /// 被另一块原地换下的（点另一个会话，从页进会话、从会话回页）留在那一格、垫在新块底下，等它淡入完，主区不空一下。别处走掉的当场就没了，旁边的块滑过来补上。
    private(set) var leaving: [Leaving] = []
    @ObservationIgnored private var leavingDone: Task<Void, Never>?

    struct Leaving {
        let pane: WideNavigation.Pane
        /// 垫在第几格底下；nil 是从右头滑出去。
        let under: Int?
    }

    private func facets() {
        func renew<T: Equatable>(_ facet: ReferenceWritableKeyPath<Workspace, T>, _ next: T) { if self[keyPath: facet] != next { self[keyPath: facet] = next } }
        renew(\.layout, navigation.layout)
        renew(\.mainRoute, navigation.mainRoute)
        var narrow = NarrowNavigation()
        if case .narrow(let state) = navigation { narrow = state }
        renew(\.narrowTab, narrow.tab)
        renew(\.narrowSidebar, narrow.sidebarOpen)
        renew(\.ideaDock, narrow.dock)
        narrowStacks.show(Dictionary(uniqueKeysWithValues: NarrowTab.allCases.map { ($0, narrow.stack(of: $0)) }))
    }

    func narrowStack(_ tab: NarrowTab) -> [Route] { narrowStacks[tab] ?? [] }

    private func settle(from was: WideNavigation, to now: WideNavigation) {
        #if os(macOS)
        if let opened = now.sessions.first(where: { opened in !was.sessions.contains { $0.id == opened.id } }) { replyFocus = opened.id }
        #endif
        let out = was.panes.dropFirst(now.panes.count).reversed().prefix { !now.panes.contains($0) }
        let replaced = was.panes.indices.prefix(now.panes.count).filter { index in
            let old = was.panes[index], new = now.panes[index]
            // 页换了一页、任务有了会话（`SessionRoute.page`），都还是那一块
            let stays = old.page != nil && new.page != nil || old.session != nil && old.session?.page == new.session?.page
            return !stays && !now.panes.contains(old) && !was.panes.contains(new)
        }
        leave(out.map { Leaving(pane: $0, under: nil) } + replaced.map { Leaving(pane: was.panes[$0], under: $0) })
        let moved = was.panes[was.host] != now.panes[now.host]
        if moved || openCard.map({ now.panes.contains(.card($0)) }) == true { overlay = nil }
        #if os(macOS)
        guard moved else { return }
        presses.clearSelection()
        presses.dismiss()
        pages.visit(from: was.page, to: now.page)
        #endif
    }

    private func leave(_ panes: [Leaving]) {
        guard !panes.isEmpty else { return }
        leaving = leaving.filter { old in !panes.contains { $0.pane == old.pane } } + panes
        leavingDone?.cancel()
        leavingDone = Task {
            guard (try? await Task.sleep(for: WideSlide.duration)) != nil else { return }
            leaving = []
        }
    }

    enum Overlay: Hashable {
        case card(UUID)
        case library(LibraryFile)

        init?(_ route: Route) {
            switch route {
            case .card(let id): self = .card(id)
            case .libraryFile(let file): self = .library(file)
            default: return nil
            }
        }

        var route: Route {
            switch self {
            case .card(let id): .card(id)
            case .library(let file): .libraryFile(file)
            }
        }
    }
    var openCard: UUID? { if case .card(let id)? = overlay { id } else { nil } }
    var openLibraryFile: LibraryFile? { if case .library(let file)? = overlay { file } else { nil } }
    func close(_ page: Overlay) { if overlay == page { overlay = nil } }
    var fileDrafts: [FileDraftKey: FileDraft] = [:]
    #if os(iOS)
    var projectFolders: [FolderPlace: ProjectFolder] = [:]
    #endif
    var sessionAsk: SessionAsk?
    /// 在别的设备上重新登录那台 Mac 上的一家（`LoginPanel`）
    var login: LoginAsk?
    var answering = 0
    var dropDeclines = 0
    @ObservationIgnored var completionClaims: [UUID: [UUID]] = [:]
    @ObservationIgnored var press = PressPoint()
    @ObservationIgnored let cardFlight = CardFlight()
    @ObservationIgnored var apps = ExternalApps.system
    #if os(iOS)
    var moreCard: CardMoreRequest?
    /// 见 `PagePicture`；没把天铺到边的页不在里面
    private(set) var pictures: [Route: PagePicture] = [:]

    func picture(_ picture: PagePicture, on route: Route) {
        let next = picture.isEmpty ? nil : picture
        if pictures[route] != next { pictures[route] = next }
    }
    #endif
    var voiceDetails: BubbleSource?
    var confirmsEmptyTrash = false
    var newTask: TaskStart?
    var newSession: SessionStart? {
        didSet { if let oldValue, oldValue.id != newSession?.id { settleLaunch(.form) } }
    }
    /// ⌘K 的面板开着（Mac 与 iPad 宽屏；手机的搜索是一页，`Route.search`）
    var searching = false
    #if os(macOS)
    var showsSetup = false
    /// 设置页要滚到的那一组，滚到就清掉
    var settingsGroup: String?
    var voice: VoiceCall? { services.voice.call }
    var hoveredProject: UUID?
    #else
    var menuOpen = false
    var searchFocusRequests = 0
    #endif
    var projectScope: UUID?
    var scopedProject: UUID? { catalog?.project(projectScope)?.id }
    var libraryPane = LibraryPane.rules
    var cueDrawer = false
    var railDrawer = false
    @ObservationIgnored var wideFits: WideMetrics.Fits?
    var notice: Notice? {
        didSet { if oldValue?.tone == .pick, notice?.tone != .pick, pickingDock { setDock(nil) } }
    }
    var preview: PreviewOpening?
    var dropTarget: WideDropTarget?
    @ObservationIgnored var dragging = WideDrag.unknown
    /// 点名要这个会话的回复框接焦点：别处点名的（引用、点选、再点一次已在这一排的会话），与 Mac 上新进这一排的会话（`settle`，触屏上不替人弹键盘）。
    /// 页不自己一摆出来就拿：启动时几页一起摆出来、答完题输入框重新出来，都会从别处把焦点拿走。
    var replyFocus: UUID?

    private(set) var library: AgentLibrary?
    #if os(macOS)
    private(set) var localAgents: MacAgents?
    #endif
    @ObservationIgnored private var libraryStart: Snapshot<AgentLibrary?>?

    private func follow<T: Sendable & Equatable>(
        _ value: ReferenceWritableKeyPath<Workspace, T>, _ read: @escaping @Sendable (isolated CueStore) throws -> T
    ) async {
        do {
            for try await next in services.store.observe(after: self[keyPath: value], read) { self[keyPath: value] = next }
        } catch is CancellationError {
        } catch {
            fail(error)
        }
    }

    let livePreviews: LivePreviews
    var liveFill: LiveFill?
    var liveCover: UUID?
    var worksCover: UUID?
    var chatSought: ChatSought?
    #if os(macOS)
    @ObservationIgnored var liveScanner = LiveServers()
    @ObservationIgnored var liveScanning: Task<Void, any Error>?
    @ObservationIgnored var liveTurns: [UUID: Task<LiveChannel.Reply, Never>] = [:]
    var livePhones: [LivePhone.Key: LivePhone] = [:] { didSet { syncLiveDoor() } }
    @ObservationIgnored var liveServer: (server: LiveTunnel.Server, port: UInt16)?
    @ObservationIgnored var liveServerStarting: Task<UInt16?, Never>?
    @ObservationIgnored var livePorts: [String: (ports: [Int: String], at: ContinuousClock.Instant)] = [:]
    #endif
    var paneShares: WideMetrics.Shares

    let launching = Launching()
    @ObservationIgnored var launches: [SessionLaunching.Key: SessionLaunching] = [:]
    var unsavedBodies: [UUID: UnsavedBody] = [:]
    let imports = Imports()

    @ObservationIgnored var noticeTask: Task<Void, Never>?
    @ObservationIgnored var noticeDue = ContinuousClock.now
    @ObservationIgnored var soundedNotice: UUID?
    @ObservationIgnored weak var undoManager: UndoManager?

    /// 重开时摆回的导航，只摆有东西可看的块：旧版存下的搜索页去掉（宽屏的搜索现在是面板，`searching`）；开着的预览只有 Mac 照记下的地址
    /// 接着载入（`LivePreviews.restore`），iPhone、iPad 上有哪些页面要等 Mac 答复，先收起，页头的钮随答复亮起。
    private static func restored(_ saved: SavedLayout) -> Navigation {
        guard case .wide(var state) = saved.navigation else { return saved.navigation }
        #if os(macOS)
        let previews = saved.preview != nil
        #else
        let previews = false
        #endif
        state.panes.removeAll { $0 == .page(.search) || $0.previewed != nil && !previews }
        return .wide(state)
    }

    init(services: AppServices) {
        self.services = services
        let saved = services.settings.layout
        #if os(macOS)
        let navigation = saved.map(Self.restored) ?? .wide(WideNavigation())
        #else
        let navigation = saved.map(Self.restored) ?? .narrow(NarrowNavigation())
        #endif
        (self.navigation, layout, mainRoute) = (navigation, navigation.layout, navigation.mainRoute)
        paneShares = saved?.shares ?? WideMetrics.Shares()
        services.catchUpSessionFeed()
        cue = CueWatch(services.cueFeed.read.digest, at: services.speech, local: services.cueLocal, launching: launching)
        #if os(macOS)
        sessionProjects = SessionProjects(services: services)
        livePreviews = LivePreviews()
        if case .wide(let state) = navigation, let open = state.sessions.first(where: { $0.id == state.preview }), let sessionID = open.sessionID, let target = saved?.preview {
            livePreviews.restore(target, for: open.id, sessionID: sessionID)
        }
        #else
        livePreviews = LivePreviews(remote: services.liveRemote)
        #endif
        MainThreadWatch.shared.page(navigation.trail)
        facets()
        readCatalog()
        if let catalog { leaveGonePages(in: catalog) }
        lineup.show(Lineup.Frame(self))
        readLibrary()
        for name in AppSettings.savePoints {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.saveLayout() }
            }
        }
    }

    func saveLayout() {
        var saved = SavedLayout(navigation: navigation, shares: paneShares)
        if case .wide(let state) = navigation { saved.preview = state.preview.flatMap { livePreviews[$0]?.target } }
        services.settings.layout = saved
    }

    #if os(macOS)
    func finishClosingCard() {
        guard openCard == nil else { return }
        presses.dismiss()
    }
    #endif

    func follow() async {
        async let catalog: Void = followCatalog()
        async let lineup: Void = followLineup()
        async let launches: Void = followUnresolvedLaunches()
        async let cue: Void = followCue()
        async let opens: Void = openLinks()
        async let library: Void = followLibrary()
        async let quota: Void = followFilesQuota()
        async let stopped: Void = followStoppedWork()
        async let cards: Void = followShownCards()
        async let files: Void = leaveGoneFiles()
        #if os(iOS)
        async let returns: Void = followReturns()
        #endif
        #if os(macOS)
        async let agents: Void = followLocalAgents()
        async let liveAgent: Void = serveLiveAgent()
        async let liveScan: Void = watchLiveServers()
        async let livePhones: Void = followLivePhones()
        await followSessionPlacement()
        _ = await (agents, liveAgent, liveScan, livePhones)
        #endif
        #if os(iOS)
        await returns
        #endif
        _ = await (catalog, lineup, launches, cue, opens, library, quota, stopped, cards, files)
    }

    private func followFilesQuota() async {
        var was = false
        for await over in Observations({ self.services.syncing.state.filesOverQuota }) {
            if over, !was { say(Dotted(FileStatus.overQuota), tone: .needsYou(.syncPaused)) }
            was = over
        }
    }

    /// 你在等它干活的那几块停了（`StartupIssue.stopsWork`）：诊断里列着之外，在提示里说一次：能再起的带"重试"，不能的点开是设置（诊断那一组）。
    private func followStoppedWork() async {
        var told = Set<UUID>()
        for await issues in Observations({ self.services.startupIssues }) {
            for issue in issues where issue.stopsWork && told.insert(issue.id).inserted {
                let retry = issue.restart.map { _ in NoticeAction(title: String(localized: "重试"), icon: .retry) { $0.services.restart(issue) } }
                say(Dotted(issue.text), tone: .failure, next: retry.map(Notice.Next.act) ?? .go(.settings))
            }
        }
    }

    private func followCatalog() async {
        for await _ in Observations({ self.catalogAttempt }) { await observeCatalog() }
    }

    #if os(macOS)
    private func followLocalAgents() async { await follow(\.localAgents) { [host = services.hostID] in try $0.macAgents(on: host) } }
    #endif

    private func readLibrary() {
        let host = localHost
        do {
            libraryStart = try services.store.snapshot { try $0.agentLibrary(host: host) }
            library = libraryStart?.value ?? nil
        } catch {
            fail(error)
        }
    }

    private func followLibrary() async {
        let host = localHost
        let read: @Sendable (isolated CueStore) throws -> AgentLibrary? = { try $0.agentLibrary(host: host) }
        guard let start = libraryStart else { return await follow(\.library, read) }
        do {
            for try await next in services.store.observe(from: start, read) { library = next }
        } catch is CancellationError {
        } catch {
            fail(error)
        }
    }

    private func readCatalog() {
        do {
            try DebugHooks.willReadCatalog(attempt: catalogAttempt)
            let start = try services.store.snapshot { try ProjectCatalog.read(from: $0) }
            (catalogStart, catalog, catalogFailure) = (start, start.value, nil)
        } catch {
            (catalogStart, catalog, catalogFailure) = (nil, nil, error.localizedDescription)
        }
    }

    private func observeCatalog() async {
        guard let start = catalogStart else { return }
        leaveGonePages(in: start.value)
        do {
            for try await next in services.store.observe(from: start, { try ProjectCatalog.read(from: $0) }) {
                leaveGonePages(in: next)
                catalog = next
            }
        } catch is CancellationError {
        } catch {
            catalog = nil
            catalogFailure = error.localizedDescription
        }
    }

    func retryCatalog() {
        catalogAttempt += 1
        readCatalog()
        readLibrary()
    }

    func reconcileCurrentProject() async {
        do {
            leaveGonePages(in: try await ProjectCatalog.read(from: services.store))
        } catch {
            fail(error)
        }
    }

    /// 项目、文件夹没了，开着的那一页跟着退。在换上 `next` 之前调：文件夹退回它的项目，要从旧目录里认是哪一个；那个项目也没了就接着退。
    private func leaveGonePages(in next: ProjectCatalog) {
        while let gone = shownRoutes.first(where: next.lacks) { leave(gone) }
        // 宽窄互换记下的另一边里还有删掉的项目：不认它了，换回去时从眼下这一边推（灵感与文件由盯着它们的那两条观察在换回后退掉）
        if let pair = layoutPair, (pair.narrow.routes + pair.wide.panes.compactMap(\.route)).contains(where: next.lacks) { layoutPair = nil }
        #if os(macOS)
        pages.forget(where: next.lacks)
        #endif
    }
}
