import Foundation

enum NavigationPane: String, CaseIterable {
    case projects, progress
}

/// 手机底部的几格：一天要去很多次的三处，同宽屏会话条顶上的 Cue、进展与项目。会话与全局的入口（搜索、设置、额度）在侧栏里，同宽屏的会话条。
enum NarrowTab: Int, CaseIterable, Codable {
    case cue, progress, projects

    var root: Route {
        switch self {
        case .cue: .cue
        case .progress: .progress
        case .projects: .shelf
        }
    }

    init?(root route: Route) {
        guard let tab = Self.allCases.first(where: { $0.root == route }) else { return nil }
        self = tab
    }
}

/// 手机的导航：底部几格，每格一摞自己推入的页（`stacks`，根页由格定），换格不动别的格停在哪。
/// 在页里点开的推在眼前这一格上，返回就回到点它的那一页（`push`）；从外面点进来的（通知、灵动岛、链接）与侧栏里的项目去它的家（`select`）：
/// 会话在 Cue 那一格、项目页与文件夹在项目那一格、看板的一列在进展那一格，那一摞换成只有它。同宽屏，一个会话、一个项目只在一处：在这一格打开，别的格里开着的那一页就收走。
/// 边聊边看的那条灵感（`dock`）跟着 Cue 那一摞走。侧栏（`sidebarOpen`）从左边拉出来、盖在这几格上，去了别处就收起。
struct NarrowNavigation: Equatable, Codable {
    private(set) var tab = NarrowTab.cue
    private var stacks: [NarrowTab: [Route]] = [:]
    var dock: IdeaDock?
    var sidebarOpen = false { didSet { if sidebarOpen, dock?.session == nil { dock = nil } } }

    private enum CodingKeys: CodingKey { case tab, stacks, dock }

    var path: [Route] {
        get { stack(of: tab) }
        set { set(newValue, on: tab) }
    }

    func stack(of tab: NarrowTab) -> [Route] { stacks[tab] ?? [] }

    var routes: [Route] { NarrowTab.allCases.flatMap(stack) }

    /// 这一页没了（删掉的灵感、项目、文件）：从各格的那一摞里抽掉，从它点开的会话还开着。
    mutating func leave(_ route: Route) {
        for tab in NarrowTab.allCases where stack(of: tab).contains(route) { set(stack(of: tab).filter { $0 != route }, on: tab) }
    }

    mutating func set(_ path: [Route], on tab: NarrowTab) {
        stacks[tab] = path.isEmpty ? nil : path
        if tab == .cue { dock = dock?.following(path) }
    }

    /// 换到这一格，它那一摞原样留着。还在给灵感挑会话时离开 Cue，挑就作罢。
    mutating func turn(to next: NarrowTab) {
        if next != .cue, dock?.session == nil { dock = nil }
        tab = next
        sidebarOpen = false
    }

    /// `parent`：从外面直接打开时垫在它底下的一页，返回就回到那里（文件夹底下是它的项目）。
    mutating func select(_ route: Route, over parent: Route? = nil) {
        if let home = NarrowTab(root: route) {
            turn(to: home)
            path = []
        } else if let home = Self.home(of: route) {
            turn(to: home)
            path = [parent, route].compactMap(\.self)
            path.forEach { takeOver($0) }
        } else {
            push(route)
        }
    }

    /// 还没有对话的那件有了会话：开着它的那一页就地换过去，这条会话在别处开着的那一页收走。
    mutating func begin(_ task: UUID, as session: SessionRoute) {
        guard routes.contains(.task(task)) else { return }
        for tab in NarrowTab.allCases {
            set(stack(of: tab).filter { $0 != .session(session) }.map { route in
                if case .session(let page) = route, page.unbegun == task { .session(session.taking(over: page)) } else { route }
            }, on: tab)
        }
    }

    mutating func push(_ route: Route) {
        if NarrowTab(root: route) != nil { return select(route) }
        path = path.firstIndex(of: route).map { Array(path[...$0]) } ?? path + [route]
        takeOver(route)
        sidebarOpen = false
    }

    private mutating func takeOver(_ route: Route) {
        guard Self.home(of: route) != nil else { return }
        for other in NarrowTab.allCases where other != tab { set(stack(of: other).filter { $0 != route }, on: other) }
    }

    private static func home(of route: Route) -> NarrowTab? {
        switch route {
        case .session: .cue
        case .project, .folder: .projects
        case .lane: .progress
        default: nil
        }
    }
}

struct IdeaDock: Equatable, Codable {
    let card: UUID
    var session: UUID?
    var open = false

    fileprivate func following(_ path: [Route]) -> IdeaDock? {
        guard let top = path.last else { return session == nil ? self : nil }
        guard case .session(let route) = top, route.unbegun == nil, session == nil || session == route.id else { return nil }
        var next = self
        next.session = route.id
        return next
    }
}

/// 宽屏主区从左到右的几块（`panes`，不空，窗口放得下时最多 `maxPanes` 块）。块是平等的：页、会话、灵感，谁都可以在最左。
/// 页至多一块；独占的页（进展）自己一排，不与别的并排。一个会话、一条灵感只在一处。会话的作品与正在运行的网页共用一块（`owner`），紧挨在它右边，会话离开这一排它也走。
struct WideNavigation: Equatable, Codable {
    enum Pane: Hashable, Codable {
        case page(Route)
        case session(SessionRoute)
        case card(UUID)
        case works(UUID)
        case preview(UUID)

        var page: Route? { if case .page(let route) = self { route } else { nil } }
        var session: SessionRoute? { if case .session(let route) = self { route } else { nil } }
        var card: UUID? { if case .card(let id) = self { id } else { nil } }
        var previewed: UUID? { if case .preview(let session) = self { session } else { nil } }
        /// 挂在哪个会话右边
        var owner: UUID? {
            switch self {
            case .works(let session), .preview(let session): session
            case .page, .session, .card: nil
            }
        }
        var standsAlone: Bool { page == .progress }

        var route: Route? {
            switch self {
            case .page(let route): route
            case .session(let session): .session(session)
            case .card(let id): .card(id)
            case .works, .preview: nil
            }
        }
    }

    static let maxPanes = 3
    static let empty = Pane.page(.progress)

    var panes: [Pane] = [empty] {
        didSet {
            var next = panes
            if let at = next.firstIndex(where: { $0.owner != nil }) {
                let side = next.remove(at: at)
                if let owner = next.firstIndex(where: { $0.session?.id == side.owner }) { next.insert(side, at: owner + 1) }
            }
            if next.isEmpty { next = [Self.empty] }
            if next != panes { panes = next }
        }
    }

    init(_ panes: [Pane] = [empty]) {
        self.panes = panes.isEmpty ? [Self.empty] : panes
    }

    var page: Route? { panes.lazy.compactMap(\.page).first }
    var sessions: [SessionRoute] { panes.compactMap(\.session) }
    var cards: [UUID] { panes.compactMap(\.card) }
    var preview: UUID? { panes.lazy.compactMap(\.previewed).first }
    /// 挂着的页与盖在页上的那一层所在的那一块：页；页不在这一排时是最左。
    var host: Int { panes.firstIndex { $0.page != nil } ?? 0 }

    /// 选一页：这一排里有页就原地换它，别的块留着；没有页、或选的是独占的页，整排换成它。
    mutating func select(_ route: Route) {
        let pane = Pane.page(route)
        if let index = panes.firstIndex(where: { $0.page != nil }), !pane.standsAlone { panes[index] = pane } else { panes = [pane] }
    }

    /// 在最左打开：已在这一排的挪过来，换掉原来最左那块。
    mutating func open(_ pane: Pane) {
        guard panes[0] != pane else { return }
        var next = panes.filter { $0 != pane }
        next[0] = pane
        panes = next
    }

    /// 放到第 `index` 块的位置：`replacing` 换掉那块（已在这一排的两块对调），否则插在它前面。多出 `room` 块时挤掉最右一块（不挤刚放的，也不挤它挂着的会话）。
    /// 会话与挂在它右边的那块挪位置时是一个整体（`anchor`）：挪那一块、与它对调，都是它的会话在对调，它照旧跟过去。
    /// 独占的页旁边不放东西，只能换掉它。
    @discardableResult mutating func place(_ pane: Pane, at index: Int, replacing: Bool, room: Int) -> Bool {
        var next = panes
        var index = min(max(0, index), next.count - (replacing ? 1 : 0))
        if next.contains(where: \.standsAlone), !replacing { return false }
        if let old = next.firstIndex(of: pane) {
            if replacing {
                next.swapAt(anchor(old), anchor(index))
            } else {
                next.remove(at: old)
                if old < index { index -= 1 }
                next.insert(pane, at: index)
            }
        } else if replacing {
            next[index] = pane
        } else {
            next.insert(pane, at: index)
            if next.count > max(1, room), let spare = next.lastIndex(where: { $0 != pane && !($0.session.map { $0.id == pane.owner } ?? false) }) { next.remove(at: spare) }
        }
        panes = next
        return true
    }

    /// 第 `index` 块算在哪一块上：挂着的算在它的会话上，别的就是自己。
    func anchor(_ index: Int) -> Int {
        panes[index].owner.flatMap { session in panes.firstIndex { $0.session?.id == session } } ?? index
    }

    func dropping(_ pane: Pane, at index: Int, replacing: Bool, room: Int) -> WideNavigation? {
        var next = self
        guard next.place(pane, at: index, replacing: replacing, room: room), next != self else { return nil }
        return next
    }

    /// 同 `NarrowNavigation.begin`
    mutating func begin(_ task: UUID, as session: SessionRoute) {
        guard panes.contains(.session(SessionRoute(task: task))) else { return }
        panes = panes.filter { $0 != .session(session) }.map { pane in
            if let page = pane.session, page.unbegun == task { .session(session.taking(over: page)) } else { pane }
        }
    }

    /// 开合挂在会话右边的那一块：已开着别的就换成它。
    mutating func toggle(side: Pane, room: Int) {
        let open = panes.contains(side)
        var next = self
        next.panes.removeAll { $0.owner != nil }
        if !open, let owner = next.panes.firstIndex(where: { $0.session?.id == side.owner }) {
            next.place(side, at: owner + 1, replacing: false, room: max(2, room))
        }
        self = next
    }

    mutating func close(at index: Int) {
        guard panes.indices.contains(index) else { return }
        panes.remove(at: index)
    }
}

extension Workspace {
    enum Layout { case narrow, wide }
    enum Column: Hashable {
        case main
        case beside(Int)

        static let aside = Column.beside(WideNavigation.maxPanes)

        var index: Int {
            switch self {
            case .main: 0
            case .beside(let index): index + 1
            }
        }

        init(index: Int) { self = index == 0 ? .main : .beside(index - 1) }
    }
    enum Navigation: Codable {
        case narrow(NarrowNavigation)
        case wide(WideNavigation)

        var layout: Layout {
            switch self {
            case .narrow: .narrow
            case .wide: .wide
            }
        }
    }

    /// 重开时摆回的样子（`AppSettings.layout`）：导航、宽屏各块的宽度比、开着的预览是哪个地址。
    struct SavedLayout: Codable {
        var navigation: Navigation
        var shares: WideMetrics.Shares
        var preview: LivePreview.Target?
    }

    var path: [Route] {
        get { if case .narrow(let state) = navigation { state.path } else { [] } }
        set {
            guard case .narrow(var state) = navigation else { return }
            state.path = newValue
            navigation = .narrow(state)
        }
    }

    var sidebarOpen: Bool {
        get {
            switch navigation {
            case .narrow(let state): state.sidebarOpen
            case .wide: railExpanded
            }
        }
        set {
            switch navigation {
            case .narrow(var state):
                state.sidebarOpen = newValue
                navigation = .narrow(state)
            case .wide: railExpanded = newValue
            }
        }
    }

    var mainRoute: Route {
        switch navigation {
        case .narrow(let state): state.path.last ?? state.tab.root
        case .wide(let state): state.panes.lazy.compactMap(\.route).first ?? .progress
        }
    }

    var panes: [WideNavigation.Pane] {
        if case .wide(let state) = navigation { state.panes } else { [] }
    }

    /// 宽屏这一排里的那一页；页不在这一排（或窄屏）时为 nil。
    var pageRoute: Route? {
        if case .wide(let state) = navigation { state.page } else { nil }
    }

    /// 挂着的页与盖在页上的那一层画在哪一块（`WideNavigation.host`）。
    var pageHost: Column {
        if case .wide(let state) = navigation { Column(index: state.host) } else { .main }
    }

    var shownPane: NavigationPane? {
        switch pageRoute ?? mainRoute {
        case .shelf, .project, .folder, .projectFolder, .projectFile: .projects
        case .progress, .lane: .progress
        default: nil
        }
    }

    var browseRoute: Route { Self.browseRoute(services.settings) }

    static func browseRoute(_ settings: AppSettings) -> Route {
        switch settings.navigationPane {
        case .projects: .shelf
        case .progress: .progress
        }
    }

    func selectPane(_ pane: NavigationPane) {
        services.settings.navigationPane = pane
        switch layout {
        case .narrow: selectNarrow(browseRoute)
        case .wide: selectWide(browseRoute)
        }
    }

    func remember(_ route: Route) {
        switch route {
        case .project, .folder, .shelf: services.settings.navigationPane = .projects
        case .progress, .lane: services.settings.navigationPane = .progress
        default: break
        }
    }

    func setLayout(_ next: Layout) {
        guard next != layout else { return }
        #if os(iOS)
        let searched = next == .wide ? onSearchPage : searching
        searching = false
        defer { if searched { openSearch() } }
        #endif
        switch navigation {
        case .wide(let state):
            let narrow = layoutPair.flatMap { $0.wide == state && $0.overlay == overlay ? $0.narrow : nil } ?? narrowed(state)
            layoutPair = (narrow, state, overlay)
            overlay = nil
            navigation = .narrow(narrow)
        case .narrow(let state):
            let (wide, covering) = layoutPair.flatMap { $0.narrow == state ? ($0.wide, $0.overlay) : nil } ?? Self.widened(state)
            layoutPair = (state, wide, covering)
            navigation = .wide(wide)
            overlay = covering
        }
    }

    private func narrowed(_ state: WideNavigation) -> NarrowNavigation {
        var narrow = NarrowNavigation()
        if let page = state.page { narrow.select(page, over: parent(of: page)) }
        if !state.sessions.isEmpty {
            narrow.turn(to: .cue)
            narrow.path += state.sessions.map { .session($0) }
        }
        if let card = state.cards.first {
            if case .session(let top)? = narrow.path.last { narrow.dock = IdeaDock(card: card, session: top.id) } else { narrow.push(.card(card)) }
        }
        if let overlay { narrow.push(overlay.route) }
        return narrow
    }

    /// 宽屏只摆眼前这一格的那一摞；别的格停在哪由 `layoutPair` 记着，原样换回窄屏时还在。
    /// 手机的搜索页不带到宽屏：宽屏的搜索是面板（`searching`），换过去时由 `setLayout` 打开。
    private static func widened(_ narrow: NarrowNavigation) -> (WideNavigation, Overlay?) {
        var state = narrow
        if state.path.last == .search { state.path.removeLast() }
        let covering = state.path.last.flatMap(Overlay.init)
        if covering != nil { state.path.removeLast() }
        let dock = state.dock.flatMap { $0.session == nil ? nil : $0.card }
        let sessions = state.path.reversed().prefix { if case .session = $0 { true } else { false } }.prefix(WideNavigation.maxPanes - (dock == nil ? 0 : 1)).reversed()
        if !sessions.isEmpty {
            return (WideNavigation(sessions.compactMap { if case .session(let route) = $0 { .session(route) } else { nil } } + (dock.map { [.card($0)] } ?? [])), covering)
        } else if let page = state.path.last {
            return (WideNavigation(page == .cue ? [] : [.page(page)]), covering)
        } else if state.tab != .cue {
            return (WideNavigation([.page(state.tab.root)]), covering)
        }
        return (WideNavigation(), covering)
    }
}

extension Workspace.Navigation {
    var trail: String {
        switch self {
        case .narrow(let state): return ([state.tab.root.trail] + state.path.map(\.trail)).joined(separator: " > ")
        case .wide(let state):
            return "wide " + state.panes.map { pane in
                switch pane {
                case .page(let route): route.trail
                case .session: "session"
                case .card: "card"
                case .works: "works"
                case .preview: "preview"
                }
            }.joined(separator: " | ")
        }
    }
}
