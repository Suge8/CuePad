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

nonisolated struct SessionRoute: Hashable, Codable {
    let id: UUID
    var sessionID: String?
    var seed: Snapshot<SessionDigest>?

    private enum CodingKeys: CodingKey { case id, sessionID }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
