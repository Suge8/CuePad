#if DEBUG
import CueStore
extension DebugSceneEntry {
    static let bins = DebugSceneEntry("trash", "archive") { workspace, _ in
        if DebugScene.scene == "archive" {
            await DebugScene.running("归档演示") { try await DebugScene.archiveSome(workspace.services.store) }
        }
        #if os(macOS)
        await DebugScene.seedDemo(workspace.services)
        workspace.show(DebugScene.scene == "trash" ? .trash : .archive)
        #else
        workspace.select(DebugScene.scene == "trash" ? .trash : .archive)
        #endif
    }
}

extension DebugScene {
    fileprivate static func archiveSome(_ store: CueStore) async throws {
        guard try await store.archived().isEmpty else { return }
        await seedDoneDays(store)
        let open = try await store.tasks(.todo).flatMap(\.tasks).filter { $0.parentID == nil }
        for task in open.prefix(2) + (try await store.tasksDone().prefix(6)) { _ = try await store.archive(task.id) }
        for project in try await store.projects().prefix(4) {
            let idea = try await store.cards(in: project.id).filter { !$0.isTask }.min { $0.modifiedAt < $1.modifiedAt }
            if let idea { _ = try await store.archive(idea.id) }
        }
    }
}
#endif