import CueStore
import Foundation

/// 墙上灵感的先后：置顶的在前，其余新的在前。同一天里已经摆好的不挪，新来的插到第一张比它旧的前面。
nonisolated struct WallArrangement: Equatable, Sendable {
    private let arrangedAt: Date
    private let pinned: [UUID]
    private let rest: [UUID]

    var cards: [UUID] { pinned + rest }

    init(_ cards: [Card], after last: WallArrangement?, now: Date = .now, calendar: Calendar = .current) {
        let last = last.flatMap { calendar.isDate(now, inSameDayAs: $0.arrangedAt) ? $0 : nil }
        arrangedAt = last?.arrangedAt ?? now
        pinned = Self.place(cards.filter(\.isPinned), keeping: last?.pinned ?? [])
        rest = Self.place(cards.filter { !$0.isPinned }, keeping: last?.rest ?? [])
    }

    private static func place(_ cards: [Card], keeping order: [UUID]) -> [UUID] {
        let byID = Dictionary(uniqueKeysWithValues: cards.map { ($0.id, $0) }), placed = Set(order)
        var arriving = cards.filter { !placed.contains($0.id) }.sorted(by: isNewer)[...]
        var result: [UUID] = []
        for card in order.compactMap({ byID[$0] }) {
            let newer = arriving.prefix { isNewer($0, card) }
            result += newer.map(\.id)
            arriving = arriving.dropFirst(newer.count)
            result.append(card.id)
        }
        return result + arriving.map(\.id)
    }

    private static func isNewer(_ a: Card, _ b: Card) -> Bool {
        a.modifiedAt != b.modifiedAt ? a.modifiedAt > b.modifiedAt : a.id.uuidString < b.id.uuidString
    }
}
