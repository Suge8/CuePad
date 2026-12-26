import SwiftUI

enum TaskMetrics {
    #if os(iOS)
    nonisolated static let rowHeight: CGFloat = 44
    static let caption = Typography.meta
    static let captionBold = Typography.metaBold
    static let chipTarget: CGFloat = 44
    static let titleRing: CGFloat = 24
    static let lineFont = Typography.body
    static let stepFont = Typography.secondary
    static let ring: CGFloat = 24
    static let stepRing: CGFloat = 16
    static let ringColumn: CGFloat = 44
    static let columnGap = Spacing.hair
    static let pin: CGFloat = 13
    static let rowGap: CGFloat = 0
    static let ringInset = (ringColumn - ring) / 2
    #else
    nonisolated static let rowHeight: CGFloat = 30
    static let caption = Typography.meta
    static let captionBold = Typography.metaBold
    static let chipTarget: CGFloat = 24
    static let titleRing: CGFloat = 20
    static let lineFont = Typography.bodyBold
    static let stepFont = Typography.secondary
    static let ring: CGFloat = 17
    static let stepRing: CGFloat = 13
    static let ringColumn: CGFloat = 18
    static let columnGap = Spacing.item
    static let pin: CGFloat = 12
    static let rowGap = (RowMetrics.height - rowHeight) / 2
    static let ringInset: CGFloat = 0
    #endif
}
