import Foundation

nonisolated struct PressPoint {
    private var last: (point: CGPoint, at: ContinuousClock.Instant)?

    mutating func record(_ point: CGPoint) { last = (point, .now) }

    var point: CGPoint? { last.flatMap { Self.isFresh($0.at) ? $0.point : nil } }

    var source: BubbleSource { point.map { .press($0) } ?? .unanchored }

    static func reopens(closedAt at: ContinuousClock.Instant?) -> Bool { at.map(isFresh) ?? false }

    private static let fresh: Duration = .milliseconds(900)

    private static func isFresh(_ at: ContinuousClock.Instant) -> Bool { ContinuousClock.now - at < fresh }
}
