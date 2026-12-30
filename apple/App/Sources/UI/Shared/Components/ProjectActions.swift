import CueStore
import SwiftUI

struct ProjectActions: View {
    let project: Project
    /// 项目页上文件夹另有一颗钮，不再列一遍
    var folders = true
    @Environment(Workspace.self) private var workspace

    var body: some View {
        Group { items }.menuIcons()
    }

    @ViewBuilder private var items: some View {
        let id = project.id, pinned = !project.isPinned
        Button(project.isPinned ? LocalizedStringResource("取消置顶", table: "Menu") : LocalizedStringResource("置顶", table: "Menu"), icon: project.isPinned ? .unpin : .pin) {
            workspace.perform { try await $0.updateProject(id) { $0.isPinned = pinned } }
        }
        Button(LocalizedStringResource("编辑项目…", table: "Menu"), icon: .rename) { workspace.projectForm = .init(project: project) }
        if folders {
            OpenFolderButton(project: project)
        } else {
            Button(LocalizedStringResource("新建灵感文件夹…", table: "Menu"), icon: .add) { workspace.newFolder(in: id) }
        }
        if !project.isDefault {
            Divider()
            Button(LocalizedStringResource("删除", table: "Menu"), icon: .trash, role: .destructive) { workspace.trashProject(id) }
        }
    }
}

/// 打开这个项目的文件夹：Mac 上是访达，手机与 iPad 上是文件夹页，绑在几台 Mac 上的先挑一台。没有文件夹的没有这颗；绑哪个在「编辑项目」里改。
private struct OpenFolderButton: View {
    let project: Project
    @Environment(Workspace.self) private var workspace

    var body: some View {
        #if os(macOS)
        if let directory = workspace.catalog?.directories[project.id] {
            Button(LocalizedStringResource("在访达中显示", table: "Menu"), icon: .folder) { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: directory, directoryHint: .isDirectory)]) }
                .help(UserHome.shown(directory))
        }
        #else
        let title = LocalizedStringResource("打开文件夹", table: "Menu"), bindings = workspace.bindings(of: project.id)
        if bindings.count > 1 {
            Menu(title, icon: .folder) { ForEach(bindings) { binding in Button(.verbatim(binding.macName), icon: .mac) { open(binding) } }.menuIcons() }
        } else if let only = bindings.first {
            Button(title, icon: .folder) { open(only) }
        }
        #endif
    }

    #if os(iOS)
    private func open(_ binding: DirectoryBinding) { workspace.openFolder(FolderPlace(project: project.id, host: binding.hostID)) }
    #endif
}

/// 项目页的钮。规则是文件夹里的 AGENTS.md：文件夹在 App 里就能打开的手机与 iPad 上不另摆。
struct ProjectHeadTools: View {
    let project: Project
    @Environment(Workspace.self) private var workspace

    var body: some View {
        OpenFolderButton(project: project)
        #if os(macOS)
        if let rules = workspace.rules(of: project.id) {
            Button("规则", icon: .instruction) { workspace.openLibrary(rules) }
                .help("这个项目的 AGENTS.md")
        }
        #endif
    }
}
