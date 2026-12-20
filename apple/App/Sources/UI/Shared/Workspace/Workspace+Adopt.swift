import CueStore
import CueText
import Foundation

extension Workspace {
    func adopt(_ session: SessionState) async throws -> UUID {
        try await services.store.adoptSession(session.sessionID)
    }

    func finish(_ agent: SessionListItem) async throws {
        let session = agent.state
        if let task = try await openTask(of: session) { return try await confirmComplete(task.id) }
        try await confirmComplete(nil, subtasks: nil, busy: pulse(of: agent).shown?.agentBusy == true ? session : nil) {
            try await $0.complete(try await $0.adopt(session))
        }
    }

    private func openTask(of session: SessionState) async throws -> Card? {
        let owner = try await services.store.sessionOwners([session.sessionID])[session.sessionID]
        return owner?.leaf.completedAt == nil ? owner?.task : nil
    }

    func pin(_ session: SessionState) async throws {
        let task = try await adopt(session)
        try await services.store.updateCard(task) { $0.isPinned = true }
    }

    /// 改的是显示出来的那个名字（`TaskName`）：写进会话归属的那件事（顶层任务）的标题再推给会话；不归哪件事的只改会话自己的名字。
    func rename(_ session: SessionState, to name: String, adopts: Bool) async throws {
        guard let name = SessionRename.clean(name) else { throw CueStoreError.blankDeliveryContent }
        let store = services.store
        let owner = try await store.sessionOwners([session.sessionID])[session.sessionID]
        var task = owner?.leaf.completedAt == nil ? owner?.task.id : nil
        if task == nil { task = adopts ? try await adopt(session) : owner?.task.id }
        guard let task else {
            _ = try await services.rename(session, to: name)
            return
        }
        try await store.updateCard(task) { $0.body = CueLines.joined(title: name, rest: $0.rest) }
        try await pushName(of: task, to: session.sessionID)
    }

    /// 卡的标题推给会话当名字：没给 `sessionID` 时推给卡自己的会话。
    func pushName(of card: UUID, to sessionID: String? = nil) async throws {
        let store = services.store
        guard let card = try await store.card(card), card.isTask, !card.heading.isEmpty, let sessionID = sessionID ?? card.piSessionID,
            let session = try await store.sessionItems(sessionIDs: [sessionID])[sessionID]
        else { return }
        let name = CueName.clipped(card.heading)
        guard name != session.sessionTitle(at: services.speech) else { return }
        _ = try await services.rename(session.state, to: name)
    }
}
