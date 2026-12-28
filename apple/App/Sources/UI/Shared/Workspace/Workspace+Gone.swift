import CueStore
import Foundation

extension Workspace {
    var shownRoutes: [Route] {
        let routes: [Route] = switch navigation {
        case .narrow(let state): state.routes
        case .wide(let state): state.panes.compactMap(\.route)
        }
        return routes + [overlay?.route].compactMap(\.self)
    }

    private var shownCards: Set<UUID> {
        Set(shownRoutes.compactMap { if case .card(let id) = $0 { id } else { nil } } + [openTask?.task].compactMap(\.self))
    }

    func followShownCards() async {
        var watching: Task<Void, Never>?
        var watched: Set<UUID> = []
        defer { watching?.cancel() }
        for await ids in Observations({ self.shownCards }) where ids != watched {
            watched = ids
            watching?.cancel()
            watching = ids.isEmpty ? nil : Task { await self.leaveWhenGone(ids) }
        }
    }

    /// 开着的卡在别处没了：整条删掉的（没地方再写）关掉；只是进了回收站的，灵感的编辑器留着、就地说并给恢复（`CardEditorBar`），
    /// 接着敲的字照常记进它；任务的气泡关掉、提示里说一句。本机删的由删的那一步先关掉，走不到这里。
    private func leaveWhenGone(_ ids: Set<UUID>) async {
        do {
            let reads = services.store.observe { store in
                try ids.compactMap { id in try store.card(id).map { (id, $0.deletedAt != nil) } }.reduce(into: [UUID: Bool]()) { $0[$1.0] = $1.1 }
            }
            for try await trashed in reads {
                for id in ids where trashed[id] == nil { leave(.card(id)) }
                if let task = openTask?.task, trashed[task] == true {
                    leave(.card(task))
                    say("这条任务在另一台设备上删除了", tone: .plain(.trash), next: .go(.trash))
                }
            }
        } catch is CancellationError {
        } catch {
            fail(error)
        }
    }

    func leaveGoneFiles() async {
        for await gone in Observations({ self.goneFiles }) {
            for file in gone { leave(.libraryFile(file)) }
        }
    }

    private var goneFiles: [LibraryFile] {
        guard let library else { return [] }
        return shownRoutes.compactMap { if case .libraryFile(let file) = $0, library.file(file) == nil { file } else { nil } }
    }
}
