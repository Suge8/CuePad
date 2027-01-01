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
            anchor?.laid(
                runs: runs, real: real, live: placed.last?.top ?? 0, to: placed.last.map { $0.top + $0.height } ?? 0, speaking: placed.last?.subview[ChatSpeaking.self] == true, width: width)
        }) {
            content
        }
    }
}

struct ChatRows<Item, Row: View>: View {
    let items: [Item]
    let id: KeyPath<Item, UUID>
    let spacing: CGFloat
    /// 新到的怎么进来。只写在这里：各条自己最外面再写一份 `.transition` 的话，这一份盖不住它
    let enters: (Item) -> AnyTransition
    @ViewBuilder let row: (Item) -> Row
    @Environment(\.chatAnchor) private var anchor
    @Environment(\.chatRun) private var run

    init(_ items: [Item], id: KeyPath<Item, UUID>, spacing: CGFloat, enters: @escaping (Item) -> AnyTransition, @ViewBuilder row: @escaping (Item) -> Row) {
        (self.items, self.id, self.spacing, self.enters, self.row) = (items, id, spacing, enters, row)
    }

    /// 排在排过的前面的，是往上排开的：本来就在，直接摆着。照新到的那样进来的话，刚打开、往上翻时你说的那几颗要晚三分之一秒才淡进来。
    /// 否决的方案：排开的那一次更新里关掉动画——恰好在同一次里新到的、开合的、回复框变高的也跟着没了动画。
    var body: some View {
        let ids = items.map { $0[keyPath: id] }, unrolled = Set(ids.prefix { anchor?.laid($0) == false })
        RecordingStack(spacing: spacing, laid: { [anchor, run] placed, width in
            guard let run else { return }
            anchor?.laid(rows: zip(ids, placed).map { ChatAnchor.Span(id: $0, top: $1.top, height: $1.height, lead: $1.subview[ChatSaid.self]) }, of: ids, in: run, width: width)
        }) {
            ForEach(items, id: id) { item in
                let enters = enters(item)
                row(item).chatRow(item[keyPath: id])
                    .transition(unrolled.contains(item[keyPath: id]) ? .asymmetric(insertion: .identity, removal: enters) : enters)
            }
        }
    }
}

/// 竖着排，摆好后报出每一样从哪起、多高。离上一样多远：各自说了的照它（`ChatGap`），没说的都是 `spacing`
struct RecordingStack: Layout {
    let spacing: CGFloat
    let laid: @Sendable (_ placed: [(subview: LayoutSubview, top: CGFloat, height: CGFloat)], _ width: CGFloat) -> Void

    typealias Measured = (width: CGFloat?, heights: [CGFloat])

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Measured) -> CGSize {
        let heights = heights(proposal.width, subviews, &cache)
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? subviews.map { $0.sizeThatFits(proposal).width }.max() ?? 0
        return CGSize(width: width, height: heights.reduce(0, +) + subviews.dropFirst().reduce(0) { $0 + gap($1) })
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Measured) {
        var y: CGFloat = 0, placed: [(subview: LayoutSubview, top: CGFloat, height: CGFloat)] = []
        let proposal = ProposedViewSize(width: proposal.width, height: nil)
        for (subview, height) in zip(subviews, heights(proposal.width, subviews, &cache)) {
            if !placed.isEmpty { y += gap(subview) }
            // 摆时提的尺寸与量时（`heights`）同一个：换成量出的高再提，是一个没量过的提议，每一条（连长段文字）都要再排一遍
            subview.place(at: CGPoint(x: bounds.minX, y: bounds.minY + y), anchor: .topLeading, proposal: proposal)
            placed.append((subview, y, height))
            y += height
        }
        laid(placed, bounds.width)
    }

    private func gap(_ subview: LayoutSubview) -> CGFloat { subview[ChatGap.self] ?? spacing }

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

/// 离上一样多远（`RecordingStack`）
nonisolated struct ChatGap: LayoutValueKey {
    static let defaultValue: CGFloat? = nil
}

/// 对话最末那一块里正摆着在说的那句（`LiveRound`）
nonisolated struct ChatSpeaking: LayoutValueKey {
    static let defaultValue = false
}

/// Agent 说完了的一段：从头看它时，上面露出上一条末尾这么高的一截
nonisolated struct ChatSaid: LayoutValueKey {
    static let defaultValue: CGFloat? = nil
}

extension View {
    /// 对话里的一条（`nil`：正在说的那句）。里面的位置从它的上沿量（`chatRowSpace`），它自己在哪问排版的记录（`ChatAnchor`）；里面的动画只管里面的（`geometryGroup`）。
    /// 上面把它推到哪，滚动位置是当场跟过去的（`ContentLift`）。不成组的话，里面按值挂的动画连这一截也慢慢走：它又说一段（`SpokenBeat` 带着动画让开一档）
    /// 和上面多出一条恰好同一次到时，眼前的先跳开一条气泡那么高，再滑回来。
    func chatRow(_ id: UUID?) -> some View { environment(\.chatRow, id).coordinateSpace(.named(chatRowSpace)).geometryGroup() }
}

nonisolated let chatRowSpace = "ChatRow"

extension EnvironmentValues {
    @Entry var chatAnchor: ChatAnchor?
    /// 排着的这几条是哪一段（`ChatSegments`）
    @Entry var chatRun: UUID?
    /// 排着的是哪一条（`View.chatRow`）
    @Entry var chatRow: UUID?
    @Entry var chatOnScreen: Set<UUID> = []
}
