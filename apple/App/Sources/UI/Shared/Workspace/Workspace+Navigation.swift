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
        return sessions.map { ViewerKeeper.Page(id: $0.id, sessionID: $0.sessionID) }
    }

    func show(_ route: Route) {
        openTask = nil
        switch layout {
        case .narrow: showNarrow(route)
        case .wide: selectWide(route)
        }
    }

    func select(_ route: Route) {
        openTask = nil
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
            if openTask?.task == id { openTask = nil }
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

    func open(_ target: CueWakeHeader.Target) {
        switch target {
        case .session(let id, let sessionID): openSession(id, sessionID: sessionID)
        case .task(let id): enter(task: id)
        case .memory(let id): cue.raise(to: id)
        case .schedules: cue.showsSchedules = true
        }
    }

    func open(_ card: Card) {
        if card.isTask { return openTask(card) }
        openTask = nil
        if card.isFolder { return push(.folder(card.id)) }
        showEditor(card.id)
    }

    func openSession(_ id: UUID, sessionID: String? = nil, in column: Column = .main) {
        guard let route = sessionRoute(id, sessionID: sessionID) else { return }
        openTask = nil
        switch layout {
        case .narrow: showNarrow(route)
        case .wide:
            if case .session(let session) = route { openWideSession(session, in: column) }
        }
    }

    func go(to link: Route) {
        notice = nil
        guard case .session(let route) = link else { return show(link) }
        openSession(route.id, sessionID: route.sessionID)
    }

    func follow(_ next: TaskNext) {
        switch next {
        case .agent(_, let session): openSession(session.id, sessionID: session.sessionID)
        case .start(let leaf): handOff(leaf)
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
        case .session(let id): if let route = sessionRoute(id, sessionID: nil) { select(route) }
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
    fileprivate(set) var color = Palette.projectColors[0].stored
}

extension Workspace {
    func openNewProject() {
        projectForm = ProjectFormRequest(color: Palette.freshProjectColor(beside: catalog?.projects.map(\.color) ?? []))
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
