import SwiftUI

struct ChatStack<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: Content
    @Environment(\.chatAnchor) private var anchor

    var body: some View {
        RecordingStack(spacing: spacing, laid: { [anchor] placed, width in
            var runs: [ChatAnchor.Span] = [], real: Set<UUID> = []
            for (subview, top, height) in placed {
                guard let tag = subview[ChatRun.self] else { continue }
                runs.append(ChatAnchor.Span(id: tag.id, top: top, height: height))
                if tag.real { real.insert(tag.id) }
            }
            anchor?.laid(runs: runs, real: real, to: placed.last.map { $0.top + $0.height } ?? 0, width: width)
        }) {
            content
        }
    }
}

struct ChatRows<Item, Row: View>: View {
    let items: [Item]
    let id: KeyPath<Item, UUID>
    let spacing: CGFloat
    @ViewBuilder let row: (Item) -> Row
    @Environment(\.chatAnchor) private var anchor
    @Environment(\.chatRun) private var run

    init(_ items: [Item], id: KeyPath<Item, UUID>, spacing: CGFloat, @ViewBuilder row: @escaping (Item) -> Row) {
        (self.items, self.id, self.spacing, self.row) = (items, id, spacing, row)
    }

    var body: some View {
        RecordingStack(spacing: spacing, laid: { [ids = items.map { $0[keyPath: id] }, anchor, run] placed, width in
            guard let run else { return }
            anchor?.laid(rows: zip(ids, placed).map { ChatAnchor.Span(id: $0, top: $1.top, height: $1.height) }, of: ids, in: run, width: width)
        }) {
            ForEach(items, id: id) { row($0).environment(\.chatRow, $0[keyPath: id]) }
        }
    }
}

private struct RecordingStack: Layout {
    let spacing: CGFloat
    let laid: @Sendable (_ placed: [(subview: LayoutSubview, top: CGFloat, height: CGFloat)], _ width: CGFloat) -> Void

    typealias Measured = (width: CGFloat?, heights: [CGFloat])

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Measured) -> CGSize {
        let heights = heights(proposal.width, subviews, &cache)
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? subviews.map { $0.sizeThatFits(proposal).width }.max() ?? 0
        return CGSize(width: width, height: heights.reduce(0, +) + spacing * CGFloat(max(0, heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Measured) {
        var y: CGFloat = 0, placed: [(subview: LayoutSubview, top: CGFloat, height: CGFloat)] = []
        let proposal = ProposedViewSize(width: bounds.width, height: nil)
        for (subview, height) in zip(subviews, heights(bounds.width, subviews, &cache)) {
            // 摆时提的尺寸与量时（`heights`）同一个：换成量出的高再提，是一个没量过的提议，每一条（连长段文字）都要再排一遍
            subview.place(at: CGPoint(x: bounds.minX, y: bounds.minY + y), anchor: .topLeading, proposal: proposal)
            placed.append((subview, y, height))
            y += height + spacing
        }
        laid(placed, bounds.width)
    }

    func makeCache(subviews: Subviews) -> Measured { (nil, []) }

    func updateCache(_ cache: inout Measured, subviews: Subviews) { cache = (nil, []) }

    private func heights(_ width: CGFloat?, _ subviews: Subviews, _ cache: inout Measured) -> [CGFloat] {
        if cache.heights.count != subviews.count || cache.width != width {
            cache = (width, subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height })
        }
        return cache.heights
    }
}

nonisolated struct ChatRun: LayoutValueKey, Equatable {
    let id: UUID
    let real: Bool

    static let defaultValue: ChatRun? = nil
}

extension EnvironmentValues {
    @Entry var chatAnchor: ChatAnchor?
    /// 排着的这几条是哪一段（`ChatSegments`）
    @Entry var chatRun: UUID?
    /// 排着的是哪一条（`ChatRows`）
    @Entry var chatRow: UUID?
    @Entry var chatOnScreen: Set<UUID> = []
}
