import CueStore
import Foundation

nonisolated enum Route: Hashable, Codable {
    case shelf
    case project(UUID)
    case folder(UUID)
    case projectFolder(FolderPlace)
    /// 项目文件夹里的一份；`line`：打开时停在第几行
    case projectFile(FolderPlace, String, line: Int?)
    case archive
    case trash
    case library
    case libraryFile(LibraryFile)
    case settings
    case conflicts
    case progress
    /// 待办、已完成单独开成一页（`LanePage`），从总览点进去
    case lane(TaskBoard.Column)
    case cue
    case search
    case card(UUID)
    case session(SessionRoute)

    static func session(_ id: UUID, sessionID: String? = nil, seed: Snapshot<SessionDigest>? = nil) -> Route {
        .session(SessionRoute(id: id, sessionID: sessionID, seed: seed))
    }

    static func session(_ sessionID: String) -> Route { .session(SessionState.recordID(sessionID: sessionID), sessionID: sessionID) }

    /// 还没有对话的一件任务
    static func task(_ id: UUID) -> Route { .session(SessionRoute(task: id)) }

    var unbegun: UUID? { if case .session(let session) = self { session.unbegun } else { nil } }
}

extension Route {
    var trail: String {
        switch self {
        case .shelf: "shelf"
        case .project: "project"
        case .folder: "folder"
        case .projectFolder: "projectFolder"
        case .projectFile: "projectFile"
        case .archive: "archive"
        case .trash: "trash"
        case .library: "library"
        case .libraryFile: "libraryFile"
        case .settings: "settings"
        case .conflicts: "conflicts"
        case .progress: "progress"
        case .lane: "lane"
        case .cue: "cue"
        case .search: "search"
        case .card: "card"
        case .session: "session"
        }
    }
}

/// 一条对话。任务还没有对话时按任务认：`id` 就是它的；有了会话，这一页就地换成那条会话（`Workspace.begin`），不重建。
nonisolated struct SessionRoute: Hashable, Codable {
    let id: UUID
    var sessionID: String?
    /// 从哪件还没有对话的任务打开的
    private(set) var task: UUID?
    var seed: Snapshot<SessionDigest>?
    /// 打开时停在哪：点一件做完的任务进来，是对话里它做完的那一行（`FinishedTask.id`）
    var finish: UUID?
    /// 手机上从点它的那一行长出来（`zoomSource`）；没有那一行的照常推入
    var grows = false

    private enum CodingKeys: CodingKey { case id, sessionID, task }

    init(id: UUID, sessionID: String? = nil, seed: Snapshot<SessionDigest>? = nil) {
        (self.id, self.sessionID, self.seed) = (id, sessionID, seed)
    }

    init(task: UUID, grows: Bool = false) { (id, self.task, self.grows) = (task, task, grows) }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// 还没有对话的那件任务
    var unbegun: UUID? { task == id ? task : nil }

    /// 页与宽屏的那一块按它认：有了会话还是同一页
    var page: UUID { task ?? id }

    /// `page` 上的那件有了这条会话：还是那一页，换成它
    func taking(over page: SessionRoute) -> SessionRoute {
        var route = self
        (route.task, route.grows) = (page.task, page.grows)
        return route
    }
}
