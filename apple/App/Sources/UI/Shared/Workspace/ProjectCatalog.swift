import CueStore
import Foundation

nonisolated struct ProjectCatalog: Equatable, Sendable {
    var projects: [Project]
    var folders: [IdeaFolder]
    var summaries: [UUID: ProjectSummary]
    var taskCounts: [UUID: TaskCounts]
    var directories: [UUID: String]
    var bindings: [DirectoryBinding]
    var workMac: MacAgents?
    /// 说过再见的几台 Mac
    var offMacs: Set<String>

    var openTasks: [UUID: Int] { taskCounts.mapValues(\.open) }

    func project(_ id: UUID?) -> Project? {
        id.flatMap { id in projects.first { $0.id == id } }
    }

    func folder(_ id: UUID?) -> IdeaFolder? {
        id.flatMap { id in folders.first { $0.id == id } }
    }

    func folders(in project: UUID) -> [IdeaFolder] { folders.filter { $0.projectID == project && !$0.isArchived } }

    /// 这一页是哪个项目的：项目页，或它的一个文件夹。
    func home(of route: Route?) -> UUID? {
        switch route {
        case .project(let id)?: id
        case .folder(let id)?: folder(id)?.projectID
        case .projectFolder(let place)?, .projectFile(let place, _, _)?: place.project
        default: nil
        }
    }

    /// 这一页的项目或文件夹已经没了。
    func lacks(_ route: Route) -> Bool {
        switch route {
        case .project(let id): project(id) == nil
        case .folder(let id): folder(id) == nil
        case .projectFolder(let place), .projectFile(let place, _, _): !bindings.contains { $0.projectID == place.project && $0.hostID == place.host }
        default: false
        }
    }

    static func read(from store: isolated CueStore) throws -> ProjectCatalog {
        let summaries = try store.projectSummaries()
        return ProjectCatalog(
            projects: try store.projects(),
            folders: try store.folders(),
            summaries: Dictionary(uniqueKeysWithValues: summaries.map { ($0.projectID, $0) }),
            taskCounts: try store.taskCounts(),
            directories: try store.projectDirectories(),
            bindings: try store.directoryBindings(),
            workMac: try store.workMac().map(store.macAgents(on:)),
            offMacs: try store.macsSaidGoodbye())
    }
}
