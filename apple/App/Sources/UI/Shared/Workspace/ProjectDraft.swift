import CueStore
import Foundation

struct ProjectDraft {
    let project: Project?
    var name: String
    var icon: ProjectIcon
    var color: String

    static let namePrompt = String(localized: "名称")

    init(_ request: ProjectFormRequest) {
        let project = request.project
        self.project = project
        name = project?.shownName ?? ""
        icon = ProjectIcon(stored: project?.icon)
        color = project?.color ?? Palette.projectColors[0].stored
    }

    var title: String { project == nil ? String(localized: "新建项目") : String(localized: "编辑项目") }
    var confirm: String { project == nil ? String(localized: "创建") : String(localized: "保存") }
    var canSave: Bool { !trimmedName.isEmpty }

    var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }

    /// `also` 接在名字、图标写好之后：绑文件夹、打开新建的
    func save(in workspace: Workspace, also: @escaping @MainActor (UUID) async throws -> Void) -> Bool {
        guard canSave else { return false }
        let name = trimmedName == project?.shownName ? project?.name ?? trimmedName : trimmedName
        let store = workspace.services.store, existing = project?.id, icon = icon.rawValue, color = color
        let was = project.map { (name: $0.name, icon: ProjectIcon(stored: $0.icon).rawValue, color: $0.color) }
        workspace.attempt {
            let id = if let existing { existing } else { try await store.createProject(name: name, color: color, icon: icon).id }
            // 只写这回改的：表单开着时别处改了别的，不拿旧值盖回去
            try await store.updateProject(id) {
                if name != was?.name { $0.name = name }
                if icon != was?.icon { $0.icon = icon }
                if color != was?.color { $0.color = color }
            }
            try await also(id)
        }
        return true
    }
}
