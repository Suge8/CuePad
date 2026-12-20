import CueStore
import Foundation

struct SessionStart: Identifiable {
    let id = UUID()
    var project: UUID?
    /// 打开时输入框里先填好的（交给新会话时：接着做的那句与它的任务）
    var draft = ComposerDraft()

    func place(among places: [ProjectFolders.LaunchPlace]) -> ProjectFolders.LaunchPlace? {
        project.flatMap { project in places.first { $0.project.id == project } } ?? places.first
    }
}

extension Workspace {
    /// 交给新会话：开新会话的输入框（用哪家、哪个模型在那里换），先填好接着做的那句，会话挂着没做完的任务的把任务也带上（开出的会话接着挂在它上面）。
    /// 那句话指向原来那个会话的记录：这台 Mac 上认得它的文件就给路径，不然给哪家、会话 id。
    func handOver(_ session: SessionState) {
        do {
            let (file, task, name) = try services.store.snapshot { store in
                (
                    try store.indexedSession(session.sessionID)?.path, try store.tasks(boundTo: session.sessionID).first { $0.task.status != .done }?.task,
                    try store.names(of: [session])[session.sessionID]?.title ?? session.title
                )
            }.value
            var draft = ComposerDraft()
            if let task { draft.attach(task) }
            let record = file.map { String(localized: "会话记录：\($0)") }
                ?? String(localized: "\(session.agent.known?.name ?? session.agent.rawValue) 的会话 \(session.sessionID)")
            draft.text = String(localized: "接着「\(name)」做下去，先看它最后几轮做到了哪。\(record)")
            newSession = SessionStart(project: session.projectID, draft: draft)
        } catch {
            fail(error)
        }
    }
}
