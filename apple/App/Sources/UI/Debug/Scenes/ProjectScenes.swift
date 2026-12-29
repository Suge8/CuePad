#if DEBUG
import CueStore
import Foundation

extension DebugSceneEntry {
    /// project、projectform、sidebar、collapsed、folder：项目页与外框。folder 打开这个项目的第一个灵感文件夹。
    /// projectform 是项目表单（给了 `-CuePadProject` 是编辑该项目，否则新建；
    /// Mac 的表单经浮层弹出，在 `projectFormIfAsked`）；sidebar 是拉出侧栏（手机；给了 `-CuePadProject` 先打开那个项目）；collapsed（Mac）收起侧栏。
    static let project = DebugSceneEntry("project", "projectform", "sidebar", "collapsed", "folder", prepare: DebugScene.openProject)
}

extension DebugScene {
    fileprivate static func openProject(_ workspace: Workspace, _ project: UUID?) async throws {
        if scene == "folder" {
            let folders = try await workspace.services.store.folders()
            if let folder = folders.first(where: { project == nil || $0.projectID == project }) { workspace.select(.folder(folder.id)) }
            return
        }
        #if os(iOS)
        switch scene {
        case "projectform":
            let existing = if let project { try await workspace.services.store.project(project) } else { Project?.none }
            workspace.projectForm = .init(project: existing)
        case "sidebar":
            if let project { workspace.select(.project(project)) }
            workspace.sidebarOpen = true
        default:
            if let project { workspace.select(.project(project)) }
        }
        #else
        if scene == "collapsed" { workspace.sidebarOpen = false }
        #endif
    }
}
#endif
