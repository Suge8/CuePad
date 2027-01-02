import CueStore
import Foundation

extension Workspace {
    /// 没点名时说的是开着预览的那个会话，没有就是这一排最左的会话；窄屏是路上最顶上的会话页。
    var liveSession: SessionRoute? {
        switch layout {
        case .wide: panes.lazy.compactMap(\.session).first { $0.id == previewed } ?? panes.lazy.compactMap(\.session).first
        case .narrow: if case .session(let route)? = path.last { route } else { nil }
        }
    }

    private var previewed: UUID? { panes.lazy.compactMap(\.previewed).first }

    func showsLivePreview(_ session: UUID) -> Bool {
        switch layout {
        case .wide: previewed == session
        case .narrow: liveCover == session && liveSession?.id == session
        }
    }

    func livePages(_ session: UUID) -> [URL] { livePreviews.pages(session) }

    func hasLivePage(_ session: UUID) -> Bool { !livePages(session).isEmpty }

    func liveButton(_ session: UUID) -> LiveButton? {
        if showsLivePreview(session), let preview = livePreviews[session] { return .open(preview.address) }
        return livePages(session).first.map(LiveButton.closed)
    }

    func toggleLivePreview(of session: SessionRoute? = nil) {
        guard let route = session ?? liveSession else { return }
        let opening = !showsLivePreview(route.id)
        if opening, !livePreviews.show(route.id, sessionID: route.sessionID) { return }
        switch navigation {
        case .wide(var state):
            state.toggle(side: .preview(route.id), room: wideRoom)
            presentWide(state)
        case .narrow:
            liveCover = opening ? route.id : nil
        }
    }

    func pickElement() {
        guard let route = liveSession, let preview = livePreviews[route.id] else { return }
        if preview.picking { return preview.cancelPick() }
        Task {
            guard let element = await preview.pick() else { return }
            services.settings.quote(element, for: route.id)
            if layout == .narrow { (liveCover, worksCover) = (nil, nil) } else { endLiveFill() }
            replyFocus = route.id
        }
    }
}
