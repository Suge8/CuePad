import CueStore
import SwiftUI

/// 归档：收起来的东西还是原来的样子，任务同做完的那面墙（`BoardTaskCard`），灵感与文件夹同项目的墙。是什么由一段的标题说，不靠图标猜。
/// 长按、右键里恢复（`CardMenu`）；任务点开进它的对话，灵感进编辑器。
struct ArchiveWall: View {
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var archive: Archive?
    @State private var opened: PreviewOpening?
    @State private var width: CGFloat?

    var body: some View {
        ScrollView {
            if let archive, let width {
                if archive.isEmpty {
                    EmptyState(mascot: .clean, title: "没有归档内容", message: "归档的灵感与任务会显示在这里")
                        #if os(iOS)
                        .padding(.horizontal, Spacing.block)
                        #endif
                } else {
                    let across = taskAcross(width)
                    LazyVStack(alignment: .leading, spacing: 0) {
                        wall("已完成", archive.done, across: across, tile: task)
                        wall("未完成", archive.open, across: across, tile: task)
                        wall("灵感", archive.ideas, across: ideaAcross(width), tile: idea)
                    }
                    .padding(.horizontal, Spacing.page).padding(.top, Spacing.item)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width - 2 * Spacing.page } action: { width = $0 }
        .animation(Motion.travel, value: archive)
        .previewPresenter($opened, reply: .cue)
        .observing(services.store, into: $archive, onError: workspace.fail) { try Archive.read(from: $0) }
    }

    /// 按第几张起认，不按头一张是谁认：恢复一件时后面的往前补一格，不是每行都换掉。同一个懒加载栈里不能有两行认成同一个，所以带上是哪一段。
    private struct Line: Hashable {
        let part: String
        let start: Int
    }

    @ViewBuilder private func wall<Item: Identifiable>(
        _ title: LocalizedStringResource, _ items: [Item], across: Int, @ViewBuilder tile: @escaping (Item) -> some View
    ) -> some View {
        if !items.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                Text(title).font(Typography.sectionTitle).foregroundStyle(palette.ink)
                Text(items.count, format: .number).font(Typography.secondary).foregroundStyle(palette.ink3).counting(items.count)
            }
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            .padding(.horizontal, Spacing.tight).padding(.bottom, Spacing.group)
            ForEach(stride(from: 0, to: items.count, by: across).map { Line(part: title.key, start: $0) }, id: \.self) { line in
                let end = min(line.start + across, items.count)
                TileRow(items: Array(items[line.start..<end]), across: across) { tile($0).transition(.opacity) }
                    .padding(.bottom, end == items.count ? Spacing.section : Spacing.part)
            }
        }
    }

    private func task(_ item: TaskBoard.Item) -> some View { BoardTaskCard(item: item, look: .tile(alone: false), opened: $opened) }

    private func idea(_ tile: WallTile) -> some View {
        VStack(alignment: .leading, spacing: Spacing.glyph) {
            if tile.card.isFolder { FolderTile(tile: tile) } else { IdeaTile(entry: tile.entry) }
            if let project = workspace.catalog?.project(tile.card.projectID) { BoardProjectTag(project: project, marked: true) }
        }
    }

    private var wide: Bool { workspace.layout == .wide }
    private func taskAcross(_ width: CGFloat) -> Int { wide ? Self.fitting(Self.tile, in: width) : typeSize.isAccessibilitySize ? 2 : 3 }
    private func ideaAcross(_ width: CGFloat) -> Int { typeSize.isAccessibilitySize ? 1 : Self.fitting(wide ? IdeaGrid.wide : IdeaGrid.narrow, in: width) }
    private static func fitting(_ least: CGFloat, in width: CGFloat) -> Int { max(1, Int((width + Spacing.item) / (least + Spacing.item))) }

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
