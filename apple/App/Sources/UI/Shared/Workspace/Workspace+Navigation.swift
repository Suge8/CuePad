import CueStore
import Foundation
import Observation

extension Workspace {
    var currentProject: UUID? {
        projectRoutes.last.flatMap { catalog?.home(of: $0) }
    }

    /// 眼前这一页是文件夹时是哪一个：新记的灵感直接放在里面。
    var currentFolder: IdeaFolder? {
        guard case .folder(let id)? = projectRoutes.last, let folder = catalog?.folder(id), !folder.isArchived else { return nil }
        return folder
    }

    private var projectRoutes: [Route] {
        (layout == .narrow ? path : [pageRoute].compactMap(\.self)).filter { catalog?.home(of: $0) != nil }
    }

    var shownSessions: [ViewerKeeper.Page] {
        let sessions: [SessionRoute]
        switch navigation {
        case .narrow(let state):
            if case .session(let route)? = state.path.last { sessions = [route] } else { sessions = [] }
        case .wide(let state):
            sessions = state.sessions
        }
        return sessions.filter { $0.unbegun == nil }.map { ViewerKeeper.Page(id: $0.id, sessionID: $0.sessionID) }
    }

    func show(_ route: Route) {
        switch layout {
        case .narrow: showNarrow(route)
        case .wide: selectWide(route)
        }
    }

    func select(_ route: Route) {
        switch layout {
        case .narrow: selectNarrow(route)
        case .wide: selectWide(route)
        }
    }

    func push(_ route: Route) {
        switch layout {
        case .narrow: pushNarrow(route)
        case .wide: selectWide(route)
        }
    }

    func leave(_ route: Route) {
        switch route {
        case .card(let id):
            close(.card(id))
            leave(.task(id))
        case .libraryFile(let file): close(.library(file))
        default: break
        }
        switch navigation {
        case .narrow(var state):
            if case .card(let id) = route, state.dock?.card == id { state.dock = nil }
            state.leave(route)
            if case .narrow(let was) = navigation, was != state { navigation = .narrow(state) }
        case .wide(var state):
            if let index = state.panes.firstIndex(where: { $0.card.map { .card($0) == route } ?? false }) {
                state.close(at: index)
                navigation = .wide(state)
            } else if case .session(let session) = route, let index = state.panes.firstIndex(of: .session(session)) {
                state.close(at: index)
                navigation = .wide(state)
            } else if state.page == route {
                selectWide(parent(of: route) ?? browseRoute)
            }
        }
    }

    func parent(of route: Route) -> Route? {
        guard case .folder = route else { return nil }
        return catalog?.home(of: route).map(Route.project)
    }

    func back() {
        switch layout {
        case .narrow: if !path.isEmpty { path.removeLast() }
        case .wide: if overlay != nil { overlay = nil } else { closeColumn(.main) }
        }
    }

    func open(_ target: CueTarget) {
        switch target {
        case .session(let id, let sessionID): openSession(id, sessionID: sessionID)
        case .task(let id): enter(task: id)
        case .memory(let id): cue.raise(to: id)
        case .schedules: cue.showsSchedules = true
        }
    }

    func open(_ card: Card, grows: Bool = false) {
        if card.isTask { return enter(task: card.id, grows: grows) }
        if card.isFolder { return push(.folder(card.id)) }
        showEditor(card.id)
    }

    func openSession(_ id: UUID, sessionID: String? = nil, in column: Column = .main) {
        if let route = sessionRoute(id, sessionID: sessionID) { open(route, in: column) }
    }

    private func open(_ route: SessionRoute, in column: Column) {
        switch layout {
        case .narrow: pushNarrow(.session(route))
        case .wide: openWideSession(route, in: column)
        }
    }

    /// 点一件任务进它的对话：在哪条会话里、停在哪一行由 `CueStore.talk` 定；还没有对话的也是那一页，写好的那句等着发出去（`SessionPage`）。
    /// 看板、列表、搜索、Cue 页、链接点任务都走这里。`grows`：点的是列表里的一行，没开始的那句话从它长成一页；进对话的一律推入。
    func enter(task id: UUID, in column: Column = .main, grows: Bool = false) {
        do {
            let (card, talk) = try services.store.snapshot { store in (try store.card(id), try store.talk(of: id)) }.value
            guard let card, card.deletedAt == nil else { return say("这件任务已删除", tone: .plain(.trash)) }
            guard let talk else { return open(SessionRoute(task: id, grows: grows && card.status != .done), in: column) }
            guard var route = sessionRoute(talk.session.id, sessionID: talk.session.sessionID) else { return }
            if let finish = talk.finish {
                // 新打开的一页一出来就停在那里（`ChatFollow.toward`）；已经开着的滑过去
                route.finish = finish
                chatSought = ChatSought(session: route.id, entry: finish, work: nil)
            }
            open(route, in: column)
        } catch {
            fail(error)
        }
    }

    /// 还没有对话的那件有了会话（发出去开成了、交给了开着的、在别处开了工）：开着它的那一页就地换成这条会话，对话先读好，换过去的那一帧就在。
    func begin(_ task: UUID, as sessionID: String) {
        guard shownRoutes.contains(.task(task)) else { return }
        let id = SessionState.recordID(sessionID: sessionID)
        let route = SessionRoute(id: id, sessionID: sessionID, seed: try? services.store.snapshot { try SessionDigest.read(id, sessionID: sessionID, from: $0) })
        #if os(iOS)
        pictures[.session(route)] = pictures.removeValue(forKey: .task(task))
        #endif
        switch navigation {
        case .narrow(var state):
            state.begin(task, as: route)
            navigation = .narrow(state)
        case .wide(var state):
            state.begin(task, as: route)
            navigation = .wide(state)
        }
    }

    func go(to link: Route) {
        notice = nil
        guard case .session(let route) = link else { return show(link) }
        if let task = route.unbegun { return enter(task: task) }
        openSession(route.id, sessionID: route.sessionID)
    }

    func follow(_ next: TaskNext) {
        switch next {
        case .agent(_, let session): openSession(session.id, sessionID: session.sessionID)
        case .start(let leaf): start(leaf)
        }
    }

    func showProject(number: Int) {
        guard let projects = catalog?.projects, projects.indices.contains(number - 1) else { return }
        show(.project(projects[number - 1].id))
    }

    func newCard() {
        let project = currentProject ?? Project.defaultID
        attempt { self.open(try await self.createCard(in: project, folder: self.currentFolder?.id)) }
    }

    func speakToCue() {
        show(.cue)
        cueFocusPending = true
    }

    func open(_ link: DeepLink) {
        switch link {
        case .speak: speakToCue()
        case .project(let id): if let catalog, catalog.project(id) == nil { show(.shelf) } else { show(.project(id)) }
        case .cue: show(.cue)
        case .cueSaid:
            cue.turn(to: .talk)
            show(.cue)
        case .session(let id): if let route = sessionRoute(id, sessionID: nil) { select(.session(route)) }
        case .remoteBound(let device, let error, let nonce): Task { await remoteBound(device: device, error: error, nonce: nonce) }
        case .remoteFailed(let host, let reason): remoteFailed(host: host, reason: reason)
        case .card(let id):
            let store = services.store
            attempt { if let card = try await store.card(id) { self.open(card) } }
        }
    }

    func openLinks() async {
        for await _ in Observations({ self.services.pendingDeepLink }) {
            if let link = services.consumeDeepLink() { open(link) }
        }
    }
}

struct ProjectFormRequest: Identifiable {
    let id = UUID()
    var project: Project?
    /// 新项目先给的颜色
    fileprivate(set) var color = ProjectColor.allCases[0]
}

extension Workspace {
    func openNewProject() {
        projectForm = ProjectFormRequest(color: ProjectColor.fresh(beside: catalog?.projects.map(\.color) ?? []))
    }
}

enum LibraryPane: Int, CaseIterable, Comparable {
    case rules, skills

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    var title: LocalizedStringResource {
        switch self {
        case .rules: "规则"
        case .skills: "技能"
        }
    }

    var icon: Icon {
        switch self {
        case .rules: .instruction
        case .skills: .skill
        }
    }
}
