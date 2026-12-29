import Foundation

/// 从作品页点回对话：哪个会话的哪一条，对着那一条里的哪一份。
struct ChatSought: Equatable {
    let session: UUID
    let entry: UUID
    let work: UUID?
    private let request = UUID()

    init(session: UUID, entry: UUID, work: UUID?) { (self.session, self.entry, self.work) = (session, entry, work) }
}

/// 会话旁边能开的两样：它的作品、正在运行的网页（`Workspace+Live`）。宽屏是紧挨在它右边的同一块，手机盖满屏，网页可以盖在作品上面。
extension Workspace {
    func showsWorks(_ session: UUID) -> Bool {
        switch navigation {
        case .wide(let state): state.panes.contains(.works(session))
        case .narrow: worksCover == session && liveSession?.id == session
        }
    }

    func toggleWorks(of session: UUID) {
        switch navigation {
        case .wide(var state):
            state.toggle(side: .works(session), room: wideRoom)
            presentWide(state)
        case .narrow:
            worksCover = showsWorks(session) ? nil : session
        }
    }

    /// 会话右上角那颗钮：开着的收起；没开着就开作品，还没有作品的直接开正在运行的网页。`atNewest`：对话停在最新处。
    /// 刚从作品页点回来、还停在那一带的，再开时接着那一组看。
    func toggleSide(of session: SessionRoute, hasWorks: Bool, atNewest: Bool) {
        if atNewest, chatSought?.session == session.id { chatSought = nil }
        if showsLivePreview(session.id) || !hasWorks && !showsWorks(session.id) { toggleLivePreview(of: session) } else { toggleWorks(of: session.id) }
    }

    func showInChat(_ group: WorkLog.Group, of session: UUID) {
        worksCover = nil
        chatSought = ChatSought(session: session, entry: group.entry, work: group.items.first?.id)
    }
}
