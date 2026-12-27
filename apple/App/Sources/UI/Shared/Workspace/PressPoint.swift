import Foundation

nonisolated struct PressPoint {
    private var last: (point: CGPoint, count: Int, at: ContinuousClock.Instant)?
    var lane: ClosedRange<CGFloat>?

    /// `count` 是系统数的：这是连点的第几下，不管前几下落在谁身上
    mutating func record(_ point: CGPoint, count: Int) { last = (point, count, .now) }

    /// 连点的第二下起。上一下多半点掉了盖在上面的菜单（系统的菜单没有"开着"可问），这一下穿到了底下
    var repeated: Bool { last.map { $0.count > 1 && Self.isFresh($0.at) } ?? false }

    var point: CGPoint? { last.flatMap { Self.isFresh($0.at) ? $0.point : nil } }

    /// 拖起来时抓住的那一点：还按着的就是最后这一下，不管按了多久才拖
    var grip: CGPoint? { last?.point }

    var source: BubbleSource {
        guard let point else { return .unanchored }
        return .press(point, left: lane.flatMap { $0.contains(point.x) ? $0.lowerBound : nil })
    }

    static func reopens(closedAt at: ContinuousClock.Instant?) -> Bool { at.map(isFresh) ?? false }

    private static let fresh: Duration = .milliseconds(900)

    private static func isFresh(_ at: ContinuousClock.Instant) -> Bool { ContinuousClock.now - at < fresh }
}
