import CueStore
import SwiftUI

/// 要给文件夹起名：`folder` 是改它的名，没有就在 `project` 里新建一个、把 `holding` 这几条一起放进去。
struct FolderForm {
    let id = UUID()
    let project: UUID
    var holding: [UUID] = []
    var folder: IdeaFolder?
}

extension View {
    func namesFolders(_ workspace: Workspace) -> some View { modifier(FolderNaming(workspace: workspace)) }
}

private struct FolderNaming: ViewModifier {
    let workspace: Workspace
    @State private var form: FolderForm?
    @State private var shown = false
    @State private var name = ""

    func body(content: Content) -> some View {
        let renames = form?.folder != nil
        content
            .dialog(
                renames ? "重命名文件夹" : "新建文件夹", isPresented: $shown, field: DialogField(prompt: "文件夹名", text: $name),
                buttons: [
                    DialogButton(title: "取消", role: .cancel) {},
                    DialogButton(title: renames ? "完成" : "新建", disabled: name.trimmingCharacters(in: .whitespaces).isEmpty, action: save),
                ])
            .onChange(of: workspace.folderForm?.id) {
                guard let asked = workspace.folderForm else { return }
                (form, name, shown) = (asked, asked.folder?.name ?? "", true)
                workspace.folderForm = nil
            }
    }

    private func save() {
        guard let form else { return }
        if let folder = form.folder {
            workspace.perform { [name] in try await $0.renameFolder(folder.id, name) }
        } else {
            workspace.createFolder(name, in: form.project, holding: form.holding)
        }
    }
}
