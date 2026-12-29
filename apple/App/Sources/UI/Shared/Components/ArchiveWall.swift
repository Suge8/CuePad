import CueStore
import SwiftUI

/// 归档：收起来的东西还是原来的样子，任务同做完的那面墙（`BoardTaskCard`），灵感与文件夹同项目的墙。是什么由一段的标题说，不靠图标猜。
/// 长按、右键里恢复（`CardMenu`）；点开进会话、任务卡或编辑器。
struct ArchiveWall: View {
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var archive: Archive?
    @State private var opened: PreviewOpening?

    var body: some View {
        ScrollView {
            if let archive {
                if archive.isEmpty {
                    EmptyState(mascot: .clean, title: "没有归档内容", message: "归档的灵感与任务会显示在这里")
                        #if os(iOS)
                        .padding(.horizontal, Spacing.block)
                        #endif
                } else {
                    LazyVStack(alignment: .leading, spacing: Spacing.section) {
                        tasks("已完成", archive.done)
                        tasks("未完成", archive.open)
                        ideas(archive.ideas)
                    }
                    .padding(.horizontal, Spacing.page).padding(.top, Spacing.item).padding(.bottom, Spacing.section)
                }
            }
        }
        .animation(Motion.travel, value: archive)
        .previewPresenter($opened, reply: .cue)
        .observing(services.store, into: $archive, onError: workspace.fail) { try Archive.read(from: $0) }
    }

    @ViewBuilder private func tasks(_ title: LocalizedStringResource, _ items: [TaskBoard.Item]) -> some View {
        if !items.isEmpty {
            section(title, count: items.count) {
                LazyVGrid(columns: taskColumns, spacing: Spacing.part) {
                    ForEach(items) { BoardTaskCard(item: $0, look: .tile(alone: false), opened: $opened).transition(.opacity) }
                }
            }
        }
    }

    @ViewBuilder private func ideas(_ tiles: [WallTile]) -> some View {
        if !tiles.isEmpty {
            section("灵感", count: tiles.count) {
                LazyVGrid(columns: [column(typeSize.isAccessibilitySize ? .flexible() : .adaptive(minimum: wide ? IdeaGrid.wide : IdeaGrid.narrow))], spacing: Spacing.part) {
                    ForEach(tiles) { tile in
                        VStack(alignment: .leading, spacing: Spacing.glyph) {
                            if tile.card.isFolder { FolderTile(tile: tile) } else { IdeaTile(entry: tile.entry) }
                            if let project = workspace.catalog?.project(tile.card.projectID) { BoardProjectTag(project: project, marked: true) }
                        }
                        .transition(.opacity)
                    }
                }
            }
        }
    }

    private func section(_ title: LocalizedStringResource, count: Int, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Spacing.group) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                Text(title).font(Typography.sectionTitle).foregroundStyle(palette.ink)
                Text(count, format: .number).font(Typography.secondary).foregroundStyle(palette.ink3).counting(count)
            }
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            .padding(.horizontal, Spacing.tight)
            content()
        }
    }

    private var wide: Bool { workspace.layout == .wide }
    private var taskColumns: [GridItem] { wide ? [column(.adaptive(minimum: Self.tile))] : Array(repeating: column(.flexible()), count: typeSize.isAccessibilitySize ? 2 : 3) }
    private func column(_ size: GridItem.Size) -> GridItem { GridItem(size, spacing: Spacing.item, alignment: .top) }

    private static let tile: CGFloat = 172
}

private nonisolated struct Archive: Equatable, Sendable {
    let done: [TaskBoard.Item]
    let open: [TaskBoard.Item]
    let ideas: [WallTile]

    var isEmpty: Bool { done.isEmpty && open.isEmpty && ideas.isEmpty }

    static func read(from store: isolated CueStore) throws -> Archive {
        let cards = try store.archived(), tasks = cards.filter(\.isTask), done = tasks.filter { $0.completedAt != nil }
        let parts = try TaskBoard.ItemParts(store, tally: try store.cueTally(), cards: tasks, finished: done)
        return Archive(
            done: done.map(parts.finished), open: tasks.filter { $0.completedAt == nil }.map(parts.item),
            ideas: try cards.filter { !$0.isTask }.map { WallTile($0, $0.isFolder ? try store.peek($0.id, papers: WallTile.papers) : nil) })
    }
}
