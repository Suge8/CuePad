import Foundation

/// 每一轮最后一条回复是哪条：一轮到下一句你的话（在路上的、作答的也算）之前。
nonisolated struct RoundEnds: Equatable, Sendable {
    private var past: Set<UUID> = []
    /// 最末那一轮的：它后面还没有你的话，这一轮可能还在跑
    private(set) var latest: UUID?

    enum Speaker { case you, reply }

    init() {}

    init(_ rows: some Sequence<(id: UUID, speaker: Speaker?)>) {
        for row in rows {
            switch row.speaker {
            case .reply: latest = row.id
            case .you:
                if let latest { past.insert(latest) }
                latest = nil
            case nil: break
            }
        }
    }

    /// `resting`：最末那一轮收尾了没有；`last`：对话里最后的一条
    func bar(under id: UUID, resting: Bool, last: UUID?) -> BarReveal? {
        guard id == latest else { return past.contains(id) ? .hover : nil }
        return !resting ? .waiting : id == last ? .always : .hover
    }
}

nonisolated enum BarReveal: Equatable, Sendable {
    /// 位置留着、什么都不画：到时候只是淡出来，对话不挪
    case waiting
    /// Mac 上指针移上去才显；触屏上一直显
    case hover
    case always
}
