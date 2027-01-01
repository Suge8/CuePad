import SwiftUI

struct ChatColumn<Content: View, Key: Equatable>: View {
    let followKey: Key
    let readingWidth: CGFloat
    let inset: CGFloat
    @Binding var follow: ChatFollow
    let place: ChatPlace
    let mine: Set<UUID>
    let ids: [UUID]
    let paging: ChatPaging
    let holding: Bool
    /// 从哪条看起（`ChatFollow`）
    let start: UUID?
    /// 最新处底下还有一面（Cue 页举着的那几件）
    var below: Beyond?
    @ViewBuilder let content: (ChatWindow) -> Content
    @Environment(\.replySeat) private var seat
    /// 连后面的一起记：那一条自己掉出了读的范围（排开到了最早那头，来一句新的它就掉出去），从它后面还在的第一条排（`start`），不缩回一屏——缩回去内容一下矮了几屏，可见区落在内容外、整屏空白。
    /// 在同一次更新里就接上：等 `onChange` 改记已晚了一帧，那一帧缩回去又长回来，正在看的先被甩到最早那头再滑回来。
    @State private var shown: ArraySlice<UUID>?
    @State private var highlight = ChatHighlight()
    @State private var column = UUID()
    @State private var folds = ChatFolds()
    @State private var lift = ContentLift()

    /// 记下时的可见区可能还不是最终的（iPhone 冷启动时第一次排版的窗口只有图标那么大），按那时记的条数排，可见区长大的那一帧上面就空着。
    /// 从哪条看起的话连它前面那条一起排：头一行停在顶上时，上面接着他问的那句。
    private func window(_ size: CGSize) -> Int {
        let screen = paging.first(size, ids.count), reach = (follow.toward ?? start).flatMap(ids.firstIndex).map { ids.count - $0 + 1 } ?? 0
        return min(ids.count, max(first.map { ids.count - $0 } ?? 0, screen, reach))
    }

    private var first: Int? {
        guard let shown, let first = shown.first else { return nil }
        if let index = ids.firstIndex(of: first) { return index }
        let present = Dictionary(ids.enumerated().map { ($1, $0) }) { earlier, _ in earlier }
        return shown.lazy.compactMap { present[$0] }.first
    }

    var body: some View {
        GeometryReader { proxy in
            // 排几条只看看得见的那一块：回复框占着的底下没有对话。水滴不算：它一来一去，整列都要重算
            let size = CGSize(width: proxy.size.width, height: max(0, proxy.size.height - seat.open(shown: false))), window = self.window(size), first = ids.count - window
            let margin = ChatLayout.margin(size.width, readingWidth: readingWidth, inset: inset)
            ChatScroll(readingWidth: readingWidth, inset: inset, follow: $follow, holding: holding, below: below, lift: lift, start: start) {
                content(ChatWindow(column: column, count: window, earlier: first > 0 ? paging.step(size, first) : 0) { showEarlier(size) })
                    .environment(\.chatMargin, margin)
            }
            // 条来了、走了，是当场换上的。恰好和外面的动画同一次更新时不跟着它走：整段飞过去再飞回来，又被当成他点开了一块、慢慢变高，
            // 底下的留白不填，贴着最新的停到留白的底，回答整条在上面，眼前一屏空白
            .animation(nil, value: ids)
            .overlay(alignment: .bottomTrailing) {
                ChatSteps(place: place, ids: ids, mine: mine, followKey: followKey, reading: lift.reading, below: below?.go, follow: $follow).yieldsToLine()
            }
            .onChange(of: ids, initial: true) {
                let index = self.first ?? ids.count - self.window(size)
                if shown?.first != (ids.indices.contains(index) ? ids[index] : nil) { show(from: index) }
            }
            .onChange(of: follow.wantsEarlier, initial: true) { _, wants in
                guard wants else { return }
                Task {
                    await NextFrame.drawn()
                    // 刚打开时回复框也等头一帧画完才摆上：再让一帧，两件重活不挤在一起
                    await NextFrame.wait()
                    if follow.wantsEarlier { showEarlier(size) }
                }
            }
            .onChange(of: follow.seeking) { if let target = follow.seeking { seek(target, size: size) } }
            .onChange(of: follow.arrival, initial: true) { if follow.arrival == .landed, let toward = follow.toward { highlight.flash(toward) } }
        }
        .environment(\.chatHighlight, highlight.lights)
        .environment(\.chatTarget, follow.target?.id ?? follow.start(start))
        .environment(\.chatFolds, folds)
        .environment(\.chatJump, ChatJump(column: column) { follow.seek($0) })
        .environment(\.chatStay, ChatStay(column: column) { follow.stay($0, $1) })
    }

    private func seek(_ target: ChatFollow.Target, size: CGSize) {
        highlight.flash(target.id)
        if let index = ids.firstIndex(of: target.id) { show(from: max(0, min(index - paging.step(size, index), ids.count - window(size)))) }
        follow.jump(to: target)
    }

    private func showEarlier(_ size: CGSize) {
        let first = ids.count - window(size)
        guard first > 0 else { return }
        let from = max(0, first - paging.step(size, first))
        follow.willPrepend()
        show(from: from)
    }

    private func show(from index: Int) {
        shown = ids.indices.contains(index) ? ids[index...] : nil
    }
}

nonisolated struct ChatPaging {
    let first: (_ size: CGSize, _ above: Int) -> Int
    let step: (_ size: CGSize, _ above: Int) -> Int

    /// 刚打开排满一屏，往上翻一次再排半屏、最多 `step` 条。`floor`：第几条在这么宽的一栏里至少多高（`TextFloor`），数多了就排不满。
    /// `below`：最后一条底下还站着的
    static func filling(step: Int, below: CGFloat = 0, _ floor: @escaping (_ row: Int, _ width: CGFloat) -> CGFloat) -> ChatPaging {
        func count(_ height: CGFloat, _ width: CGFloat, above: Int) -> Int {
            var sum: CGFloat = 0, count = 0
            while count < above, sum < height {
                count += 1
                sum += floor(above - count, width)
            }
            return max(count, 1)
        }
        return ChatPaging(first: { count($0.height - below, $0.width, above: $1) }, step: { min(count($0.height / 2, $0.width, above: $1), step) })
    }
}

struct ChatWindow: Equatable {
    let column: UUID
    let count: Int
    let earlier: Int
    let showEarlier: () -> Void

    nonisolated static func == (a: Self, b: Self) -> Bool { a.column == b.column && a.count == b.count && a.earlier == b.earlier }
}
