#if DEBUG && os(iOS)
import CueStore
import CueText
import Foundation

extension DebugSceneEntry {
    /// projectfolder（iOS）：项目 CuePad 的文件夹页，装的是 `-CuePadFolder <路径>` 里的文件，最近动过的三份当作刚改过；`-CuePadFileArrives <秒>` 过这么久才送到，看头一回等的那一幕。
    static let projectFolder = DebugSceneEntry("projectfolder", prepare: DebugScene.openProjectFolder)
}

extension DebugScene {
    fileprivate static func openProjectFolder(_ workspace: Workspace, _ project: UUID?) async throws {
        let store = workspace.services.store
        guard let folder = args.folder, let project = try await store.projects().first(where: { $0.name == "CuePad" }), let binding = try await store.directoryBindings().first(where: { $0.projectID == project.id })
        else { return }
        let place = FolderPlace(project: project.id, host: binding.hostID), copy = FolderCopy(place, top: try packed(URL(filePath: folder, directoryHint: .isDirectory)))
        workspace.select(.project(project.id))
        workspace.openFolder(place)
        Task {
            await Task.wait(for: .seconds(args.fileArrives))
            await running("文件夹送到") { _ = try await store.recordFolder(copy) }
        }
    }

    private static func packed(_ root: URL) throws -> Data {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let root = root.resolvingSymlinksInPath()
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys))!.compactMap { ($0 as? URL)?.resolvingSymlinksInPath() }.filter { $0.path.hasPrefix(root.path + "/") && !$0.pathComponents.contains(".git") }
        let read = try files.compactMap { file -> (path: String, date: Date, size: Int, body: Data?)? in
            let values = try file.resourceValues(forKeys: keys), size = values.fileSize ?? 0
            guard values.isRegularFile == true else { return nil }
            let body = size <= 256 << 10 ? try Data(contentsOf: file) : nil
            return (file.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/"), values.contentModificationDate ?? .distantPast, size, body.flatMap { String(data: $0, encoding: .utf8) == nil ? nil : $0 })
        }
        let fresh = read.filter { $0.body != nil }.sorted { $0.date > $1.date }.prefix(3).map(\.path), now = Date.now.timeIntervalSince1970
        return try FolderPack.build(read.map { file in
            let order = fresh.firstIndex(of: file.path), ago = order.map { [8, 64, 190][$0] } ?? 9 * 86_400
            return (FolderFile(path: file.path, kind: file.body == nil ? .other : .text, bytes: file.size, stamp: Int((now - Double(ago)) * 1e9), changes: order == nil ? nil : [TextChange(line: 4, count: 1, before: ["import Combine"])]), file.body ?? Data())
        })
    }
}
#endif
