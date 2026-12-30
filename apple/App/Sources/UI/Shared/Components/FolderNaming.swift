import CueStore
import SwiftUI

extension Workspace {
    /// 新建一个，把这几条一起放进去。
    func newFolder(in project: UUID, holding ideas: [UUID] = []) {
        askFolderName { self.createFolder($0, in: project, holding: ideas) }
    }

    func rename(_ folder: IdeaFolder) {
        askFolderName(folder.name, on: folder.id) { name in self.perform { try await $0.renameFolder(folder.id, name) } }
    }

    /// 两条叠出来的，已经建好了：起不起名都留着，问完再告诉一声、给撤销。
    func name(_ folder: IdeaFolder, undo: @escaping Undo) {
        askFolderName(on: folder.id, then: { self.say("已新建文件夹", next: .undo("新建文件夹", undo)) }) { name in self.perform { try await $0.renameFolder(folder.id, name) } }
    }

    private func askFolderName(_ now: String = "", on folder: UUID? = nil, then: @escaping @MainActor () -> Void = {}, named: @escaping @MainActor (String) -> Void) {
        askLine(.folder, "给文件夹起名", on: folder, text: now) { name in
            if !name.isEmpty, name != now { named(name) }
            then()
        }
    }
}
