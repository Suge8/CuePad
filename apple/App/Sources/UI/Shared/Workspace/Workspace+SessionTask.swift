import CueStore
import CueText
import Foundation

extension Workspace {
    /// 会话的完成走它归属的那件事：做完那件；那件已做完（多半是 Cue 叫醒它问了一句），只让会话休眠。
    func finish(_ agent: SessionListItem) async throws {
        let session = agent.state
        let owner = try await services.store.sessionOwners([session.sessionID])[session.sessionID]
        guard let owner, owner.leaf.completedAt == nil else { return sleep(session) }
        try await confirmComplete(owner.task.id)
    }

    /// 改的是显示出来的那个名字（`TaskName`）：写进会话归属的那件事（顶层任务）的标题，会话的名字由 CueStore 跟着推过去；
    /// 还不归哪件事的（没在 CuePad 里说过话的历史会话）只改会话自己的名字。
    func rename(_ session: SessionState, to name: String) async throws {
        guard let name = SessionRename.clean(name) else { throw CueStoreError.blankDeliveryContent }
        let store = services.store
        guard let owner = try await store.sessionOwners([session.sessionID])[session.sessionID] else {
            _ = try await services.rename(session, to: name)
            return
        }
        try await store.updateCard(owner.task.id) { $0.body = CueLines.joined(title: name, rest: $0.rest) }
        try await store.pushTaskNames(of: owner.task.id)
    }
}
