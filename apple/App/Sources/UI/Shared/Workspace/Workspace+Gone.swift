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

    private var shownCards: Set<UUID> { Set(shownRoutes.compactMap { if case .card(let id) = $0 { id } else { $0.unbegun } }) }

    func followShownCards() async {
        var watching: Task<Void, Never>?
        var watched: Set<UUID> = []
        defer { watching?.cancel() }
        for await ids in Observations({ self.shownCards }) where ids != watched {
            watched = ids
            watching?.cancel()
            watching = ids.isEmpty ? nil : Task { await self.keepUp(with: ids) }
        }
    }

    private nonisolated struct ShownCard: Equatable {
        let trashed: Bool
        let talks: Bool
    }

    /// 开着的卡跟着库走。在别处没了：整条删掉的（没地方再写）关掉；只是进了回收站的，灵感的编辑器留着、就地说并给恢复（`CardEditorBar`），
    /// 接着敲的字照常记进它，还没有对话的任务那一页关掉、提示里说一句。本机删的由删的那一步先关掉，走不到这里。在别处开了工：那一页换成对话（`begin`）。
    private func keepUp(with ids: Set<UUID>) async {
        do {
            let reads = services.store.observe { store in
                try ids.reduce(into: [UUID: ShownCard]()) { cards, id in
                    cards[id] = try store.card(id).map { ShownCard(trashed: $0.deletedAt != nil, talks: try store.talk(of: id) != nil) }
                }
            }
            for try await cards in reads {
                for id in ids where cards[id] == nil { leave(.card(id)) }
                for task in ids where cards[task]?.trashed == true && shownRoutes.contains(.task(task)) {
                    leave(.card(task))
                    say("这条任务在另一台设备上删除了", tone: .plain(.trash), next: .go(.trash))
                }
                if cards.values.contains(where: \.talks) { begin() }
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
