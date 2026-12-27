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
        /// 正在读的挪了、可见区还没跟过去的那一截（`ChatAnchor.Tracked`）
        var shift: CGFloat = 0
        var wrap = Wrap()
        /// 停在最新处时露着的从哪起
        var newest: CGFloat { total - seen.height }
        var end: CGFloat { newest.rounded() }
        var read: CGFloat { seen.minY.rounded() }
        var container: CGFloat { seen.height.rounded() }
        /// 滚动视图滚了多远：顶上空着的那截不是滚出来的
        var scrolled: CGFloat { read - min(0, end) }

        /// 可见区再挪 `shift` 之后离最新处够不够近，算贴着最新；往上只到头，同真的去挪时（`ContentLift.scroll`）。只在这里判，只在最后取整一次
        func near(after shift: CGFloat) -> Bool { (newest - max(seen.minY + shift, min(seen.minY, 0, newest))).rounded() <= ChatFollow.slack }
    }

    /// 只在它变了时交给 `ChatScroll`，滚动时每帧不碰页面的状态；所以可见区自己的尺寸与位置（每帧都变）只记在 `Place`，不进这里。
    /// 系统一帧里连着交几次时丢掉第三次起的（推入页面、App 刚打开时要排好几遍）。系统挪走了偏移时越线变了照样会来（`nearNewest`）。
    struct Reading: Equatable {
        var nearNewest: Bool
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
    @MainActor private var delivered: (reading: Reading, place: Place)?

    private var now: Place { place.withLock { $0 } }
    var read: CGFloat { now.read }
    var end: CGFloat { now.end }
    var near: Bool { let now = now; return now.near(after: now.shift) }
    var container: CGFloat { now.container }

    /// 露着 `seen` 这一片、内容高 `total`（其中浮着的那块占 `floating`）：记下来，报出读数
    func reading(_ seen: CGRect, of total: CGFloat, floating: CGFloat, wrap: Wrap, anchor: ChatAnchor, keeping: Bool) -> Reading {
        let tracked = anchor.track(read: seen.minY, height: seen.height, keeping: keeping), now = Place(seen: seen, total: total, shift: tracked.shift, wrap: wrap)
        place.withLock { $0 = now }
        return Reading(
            nearNewest: now.near(after: tracked.shift), nearOldest: seen.minY + tracked.shift < seen.height, height: (total - floating).rounded(), floating: floating,
            anchor: tracked, sideways: seen.minX.rounded())
    }

    /// 此刻露着哪一片，与上一次交到手里的
    @MainActor func deliver(_ reading: Reading) -> (place: Place, before: (reading: Reading, place: Place)?) {
        let place = now
        defer { delivered = (reading, place) }
        return (place, delivered)
    }
}
