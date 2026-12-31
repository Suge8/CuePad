#if os(iOS)
import CueStore
import SwiftUI

extension Workspace {
    func showEditor(_ card: UUID) { push(.card(card)) }

    func openLibrary(_ file: LibraryFile) {
        if layout == .narrow, case .libraryFile? = path.last { path[path.count - 1] = .libraryFile(file) } else { push(.libraryFile(file)) }
    }

    func sessionRoute(_ id: UUID, sessionID: String?) -> SessionRoute? {
        let seed = try? services.store.snapshot { try SessionDigest.read(id, sessionID: sessionID, from: $0) }
        return SessionRoute(id: id, sessionID: sessionID ?? seed?.value.session?.sessionID, seed: seed)
    }

    /// 手机的搜索是一页；宽屏是浮在主区上的面板（`searching`），同 Mac。
    var onSearchPage: Bool { layout == .narrow && (pageRoute ?? mainRoute) == .search }

    func openSearch() {
        if layout == .wide { return searching = true }
        searchFocusRequests += 1
        if !onSearchPage { push(.search) }
    }

    func closeSearch() {
        if searching { searching = false } else if onSearchPage { back() }
    }

    func showsAlert(about session: UUID) -> Bool { !shownSessions.contains { $0.id == session } }

    func keeps(_ notice: Notice) -> Bool {
        if notice.tone == .pick { return pickingDock }
        guard case .session(let route)? = notice.link else { return true }
        return showsAlert(about: route.id)
    }
}

extension Route {
    var isCard: Bool { if case .card = self { true } else { false } }
}

private struct ZoomNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

extension EnvironmentValues {
    var zoomNamespace: Namespace.ID? {
        get { self[ZoomNamespaceKey.self] }
        set { self[ZoomNamespaceKey.self] = newValue }
    }
}

extension View {
    @ViewBuilder func zoomed(from id: some Hashable, in namespace: Namespace.ID?) -> some View {
        if let namespace { navigationTransition(.zoom(sourceID: id, in: namespace)) } else { self }
    }

    @ViewBuilder func zoomSource(_ id: some Hashable, in namespace: Namespace.ID?) -> some View {
        if let namespace { matchedTransitionSource(id: id, in: namespace) } else { self }
    }

    /// 自己没有底的一行：长开时垫上页底，不和它盖过去的那几行叠字
    @ViewBuilder func zoomSource(_ id: some Hashable, in namespace: Namespace.ID?, on ground: Color) -> some View {
        if let namespace {
            matchedTransitionSource(id: id, in: namespace) { $0.background(ground).clipShape(.rect(cornerRadius: Radius.card)) }
        } else {
            self
        }
    }
}
#endif
