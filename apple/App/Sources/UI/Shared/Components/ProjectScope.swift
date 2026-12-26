import SwiftUI

struct ProjectScopePicker: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        @Bindable var workspace = workspace
        Picker("项目范围", selection: $workspace.projectScope) {
            Label(LocalizedStringResource("全部项目", table: "Menu"), icon: .all).tag(UUID?.none)
            ForEach(workspace.catalog?.projects ?? []) { project in
                Label { Text(project.shownName) } icon: { ProjectGlyph(project: project) }.tag(Optional(project.id))
            }
        }
    }
}

extension Workspace {
    /// 此刻只看哪个项目
    var scopeName: String { catalog?.project(scopedProject)?.shownName ?? String(localized: "全部项目") }
}
