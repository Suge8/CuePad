import CueStore
import Foundation

/// 墙上的一格：一条灵感，或一个文件夹连同它露头的几条。
nonisolated struct WallTile: Identifiable, Equatable, Sendable {
    let entry: CardEntry
    let papers: [CardEntry]
    let count: Int
    /// 文件夹按里面最近动过的那条算。
    let movedAt: Date

    static let papers = 3

    init(_ card: Card, _ peek: FolderPeek? = nil) {
        entry = CardEntry(card)
        papers = peek?.recent.map(CardEntry.init) ?? []
        count = peek?.count ?? 0
        movedAt = max(card.modifiedAt, peek?.recent.first?.modifiedAt ?? .distantPast)
    }

    var id: UUID { entry.id }
    var card: Card { entry.card }

    static func keyed(_ tiles: [WallTile]) -> [UUID: WallTile] { Dictionary(uniqueKeysWithValues: tiles.map { ($0.id, $0) }) }
}

/// 墙上的先后：置顶的在前，再是文件夹，其余灵感；各自新的在前。同一天里已经摆好的不挪，新来的插到第一张比它旧的前面。
nonisolated struct WallArrangement: Equatable, Sendable {
    private let arrangedAt: Date
    private let pinned: [UUID]
    private let folders: [UUID]
    private let ideas: [UUID]

    var tiles: [UUID] { pinned + folders + ideas }

    init(_ tiles: some Collection<WallTile>, after last: WallArrangement?, now: Date = .now, calendar: Calendar = .current) {
        let last = last.flatMap { calendar.isDate(now, inSameDayAs: $0.arrangedAt) ? $0 : nil }
        arrangedAt = last?.arrangedAt ?? now
        pinned = Self.place(tiles.filter(\.card.isPinned), keeping: last?.pinned ?? [])
        folders = Self.place(tiles.filter { !$0.card.isPinned && $0.card.isFolder }, keeping: last?.folders ?? [])
        ideas = Self.place(tiles.filter { !$0.card.isPinned && !$0.card.isFolder }, keeping: last?.ideas ?? [])
    }

    private static func place(_ tiles: [WallTile], keeping order: [UUID]) -> [UUID] {
        let byID = WallTile.keyed(tiles), placed = Set(order)
        var arriving = tiles.filter { !placed.contains($0.id) }.sorted(by: isNewer)[...]
        var result: [UUID] = []
        for tile in order.compactMap({ byID[$0] }) {
            let newer = arriving.prefix { isNewer($0, tile) }
            result += newer.map(\.id)
            arriving = arriving.dropFirst(newer.count)
            result.append(tile.id)
        }
        return result + arriving.map(\.id)
    }

    private static func isNewer(_ a: WallTile, _ b: WallTile) -> Bool {
        a.movedAt != b.movedAt ? a.movedAt > b.movedAt : (a.card.sortKey, a.id.uuidString) < (b.card.sortKey, b.id.uuidString)
    }
}
