import Synchronization
import SwiftUI

/// 对话露着哪一片：最近一次求值时的（求值不保证在主线程，同 `ChatAnchor`，所以带锁），与上一次交给 `ChatScroll` 的。
nonisolated final class ChatOffset: Sendable {
    /// 同样的内容折成多少行由这几样定。它们变了，内容变高变矮是整段重新折行，不是末尾长出来或收走了什么：不滑，也不替它留白
    struct Wrap: Equatable {
        var width: CGFloat = 0
        var size = DynamicTypeSize.large
        var weight: LegibilityWeight?
    }

    struct Place {
        /// 露着的那一片，与内容多高
        var seen = CGRect.zero
        var total: CGFloat = 0
        /// 其中浮着的那块占的
        var floating: CGFloat = 0
        /// 正在读的挪了、可见区还没跟过去的那一截（`ChatAnchor.Tracked`）
        var shift: CGFloat = 0
        /// 从头看的那一条的头一行在哪（`ChatFollow.start`）
        var start: CGFloat?
        var wrap = Wrap()
        var height: CGFloat { (total - floating).rounded() }
        /// 末尾贴着底时露着的从哪起
        var bottom: CGFloat { total - seen.height }
        /// 停在最新处时露着的从哪起：末尾贴着底，从头看的那一条的头一行最多走到顶上
        var newest: CGFloat { min(bottom, start ?? .infinity) }
        /// 就停在最新处
        var placed: Bool { abs(read - end) <= 1 }
        /// 停在那一条的头一行上，末尾还在下面
        var below: Bool { bottom - newest > ChatFollow.slack }
        var end: CGFloat { newest.rounded() }
        var read: CGFloat { seen.minY.rounded() }
        var container: CGFloat { seen.height.rounded() }
        /// 滚动视图滚了多远：顶上空着的那截不是滚出来的
        var scrolled: CGFloat { read - min(0, end) }

        /// 跟过去之后离最新处够不够近，算贴着最新。只在这里判，只在最后取整一次
        var near: Bool { (newest - seen.minY - shift).rounded() <= ChatFollow.slack }
        /// 越过了最新处，底下空着一截。两个数各自取整，差一点不算
        var past: Bool { read - end > 1 }
    }

    /// 只在它变了时交给 `ChatScroll`，滚动时每帧不碰页面的状态；所以可见区自己的尺寸与位置（每帧都变）只记在 `Place`，不进这里。
    /// 系统一帧里连着交几次时丢掉第三次起的（推入页面、App 刚打开时要排好几遍）。系统挪走了偏移时越线变了照样会来（`nearNewest`）。
    struct Reading: Equatable {
        var nearNewest: Bool
        var below: Bool
        /// 可见区的边分几趟才定下来（刚打开时），系统按前一趟放的位置就越过了：越过不多仍算贴着，不单报的话没人知道
        var past: Bool
        /// 真停在那里了：由它报这一趟停好了（`ChatScroll.land`），差得不多、`nearNewest` 一直没变的也报得到
        var placed: Bool
        var nearOldest: Bool
        var height: CGFloat
        var floating: CGFloat
        var anchor: ChatAnchor.Tracked
        /// 可见区横着偏开了多少（对话只竖着滚，应当总是 0）
        var sideways: CGFloat
    }

    private let place = Mutex(Place())
    /// 带着动画变的那次，系统还在一帧帧挪
    @MainActor var easing = false
    /// 不用 action 给的旧值：那是上一次求值，中间几次变化（打开时排开更早的一段）可能求了值却没调 action，拿它比内容变没变高会漏掉。
    @MainActor private var delivered: Place?

    private var now: Place { place.withLock { $0 } }
    /// 从头看的那一条刚出现，头一行却早已走过顶上：他看着它一路答出来的
    @MainActor var passes: Bool { now.start.map { now.seen.minY - $0 > 1 } == true && delivered.map { $0.start == nil } == true }
    func pass() { place.withLock { $0.start = nil } }

    var starts: Bool { now.start != nil }
    var placed: Bool { now.placed }
    var read: CGFloat { now.read }
    var end: CGFloat { now.end }
    var newest: CGFloat { now.newest }
    var near: Bool { now.near }
    var container: CGFloat { now.container }

    /// 露着 `seen` 这一片、内容高 `total`（其中浮着的那块占 `floating`），从 `start` 那一条看起：记下来，报出读数
    func reading(_ seen: CGRect, of total: CGFloat, floating: CGFloat, wrap: Wrap, anchor: ChatAnchor, keeping: Bool, start: UUID?) -> Reading {
        var now = Place(seen: seen, total: total, floating: floating, wrap: wrap)
        now.start = start.flatMap(anchor.start)
        let tracked = anchor.track(read: seen.minY, height: seen.height, bottom: now.bottom, newest: now.newest, keeping: keeping)
        now.shift = tracked.shift
        place.withLock { $0 = now }
        return Reading(
            nearNewest: now.near, below: now.below, past: now.past, placed: now.placed, nearOldest: seen.minY + now.shift < seen.height, height: now.height, floating: floating,
            anchor: tracked, sideways: seen.minX.rounded())
    }

    /// 此刻露着哪一片，与上一次交出去的。变了多少只拿这两份比，不看那次读数报的：一帧里连着交两次时，头一次的读数是旧的，这里与 `ChatAnchor.take` 已是最新的，
    /// 混着比会把上面收走的当成末尾收走的，底下多垫一截空白
    @MainActor func deliver() -> (place: Place, before: Place?) {
        let place = now
        defer { delivered = place }
        return (place, delivered)
    }
}
