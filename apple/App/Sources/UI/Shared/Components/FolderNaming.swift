import CueStore
import SwiftUI

/// 要问文件夹叫什么。
struct FolderForm {
    enum Ask {
        /// 新建一个，把这几条一起放进去。
        case create(project: UUID, holding: [UUID] = [])
        case rename(IdeaFolder)
        /// 两条叠出来的，已经建好了：起不起名都留着，问完再告诉一声、给撤销。
        case name(IdeaFolder, Undo)
    }

    let id = UUID()
    let ask: Ask
}

extension View {
    func namesFolders(_ workspace: Workspace) -> some View { modifier(FolderNaming(workspace: workspace)) }
}

private struct FolderNaming: ViewModifier {
    let workspace: Workspace
    @State private var ask: FolderForm.Ask?
    @State private var shown = false
    @State private var name = ""

    private var title: LocalizedStringResource {
        switch ask {
        case .create, nil: "新建文件夹"
        case .rename: "重命名文件夹"
        case .name: "给文件夹起名"
        }
    }

    private var leave: LocalizedStringResource { if case .name = ask { "以后再说" } else { "取消" } }
    private var done: LocalizedStringResource { if case .create = ask { "新建" } else { "保存" } }

    func body(content: Content) -> some View {
        content
            .dialog(
                title, isPresented: $shown, field: DialogField(prompt: "文件夹名", text: $name),
                buttons: [
                    DialogButton(title: leave, role: .cancel) {},
                    DialogButton(title: done, disabled: name.trimmingCharacters(in: .whitespaces).isEmpty, action: save),
                ])
            .onChange(of: workspace.folderForm?.id) {
                guard let asked = workspace.folderForm?.ask else { return }
                if case .rename(let folder) = asked { name = folder.name } else { name = "" }
                (ask, shown) = (asked, true)
                workspace.folderForm = nil
            }
            .onChange(of: shown) {
                if !shown, case .name(_, let undo) = ask { workspace.say("已新建文件夹", next: .undo("新建文件夹", undo)) }
            }
    }

    private func save() {
        switch ask {
        case .create(let project, let ideas): workspace.createFolder(name, in: project, holding: ideas)
        case .rename(let folder), .name(let folder, _): workspace.perform { [name] in try await $0.renameFolder(folder.id, name) }
        case nil: break
        }
    }
}
