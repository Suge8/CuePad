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
        /// 其中浮着的那块占的，连同留着的空白（`ChatFloor.Held`）
        var floating: CGFloat = 0
        /// 不连空白
        var inset: CGFloat = 0
        /// 那块里水滴占的（`ReplyParts.drops`）
        var room: CGFloat = 0
        /// 正在读的那一处：挪了、可见区还没跟过去的那一截，露着的是哪几段
        var tracked = ChatAnchor.Tracked()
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

        /// 跟过去之后离最新处还差多远；不满一屏的往下拉，拉过了头的不算离开。只在这里量，只在最后取整一次
        var left: CGFloat { (newest - max(seen.minY + tracked.shift, min(0, bottom))).rounded() }
        /// 够近了，算贴着最新
        var near: Bool { left <= ChatFollow.slack }
        /// 贴着最新。原处等着回答的不算：底下空着，不是他翻到了最底
        var nearNewest: Bool { near && !tracked.waits }
        var nearOldest: Bool { seen.minY + tracked.shift < seen.height }

        /// 连同已经定了、还没排出来的留白
        @MainActor func settled(on floor: ChatFloor) -> Place {
            var place = self
            place.floating = floor.padding(over: inset, in: container)
            place.total += place.floating - floating
            // 不满一屏的整段垫在底下，跟着挪
            place.seen.origin.y += min(0, place.bottom) - min(0, bottom)
            return place
        }
    }

    /// 只在它变了时叫一次 `ChatScroll`，滚动时每帧不碰页面的状态；所以可见区自己的尺寸与位置（每帧都变）只记在 `Place`，不进这里。
    /// 系统一帧里连着交几次时丢掉第三次起的（推入页面、App 刚打开时要排好几遍）。系统挪走了偏移时越线变了照样会来（`nearNewest`）。
    /// 只当"变了"听，里面的不拿来用：一帧里连着交两次时头一次的已经旧了，此刻怎样都问 `deliver`。
    struct Reading: Equatable {
        var nearNewest: Bool
        var below: Bool
        /// 真停在那里了：由它报这一趟停好了（`ChatScroll.land`），差得不多、`nearNewest` 一直没变的也报得到
        var placed: Bool
        var nearOldest: Bool
        var height: CGFloat
        var floating: CGFloat
        var anchor: ChatAnchor.Tracked
    }

    private let place = Mutex(Place())
    /// 不用 action 给的旧值：那是上一次求值，中间几次变化（打开时排开更早的一段）可能求了值却没调 action，拿它比内容变没变高会漏掉。
    @MainActor private var delivered: Place?

    private var now: Place { place.withLock { $0 } }
    /// 从头看的那一条刚出现，头一行却早已走过他该在的那一处（`place`）：他看着它一路答出来的，或跳到了它后头。不看滚动视图此刻在哪：它的高还没长到时够不着
    @MainActor func passes(_ place: CGFloat) -> Bool { now.start.map { place - $0 > 1 } == true && delivered.map { $0.start == nil } == true }
    func pass() { place.withLock { $0.start = nil } }

    /// 去最新处是去内容的哪：从头看的那一条的头一行，没有的到底（`.infinity`）。底在哪不报数：读数里的比滚动视图真用上的早一步，到时问它自己
    var goal: CGFloat { now.start ?? .infinity }
    var placed: Bool { now.placed }
    var below: Bool { now.below }
    var read: CGFloat { now.read }
    var end: CGFloat { now.end }
    var newest: CGFloat { now.newest }
    var bottom: CGFloat { now.bottom }
    /// 滚动视图里的内容排完该有多高：不满一屏的排满一屏
    var full: CGFloat { max(now.total, now.seen.height) }
    var left: CGFloat { now.left }
    var near: Bool { now.near }
    var container: CGFloat { now.container }

    /// 露着 `seen` 这一片、内容高 `total`（其中浮着的那块占 `floating`，不连空白 `inset`），从 `start` 那一条看起（停在可见区的 `share` 成处）：记下来，报出读数
    func reading(_ seen: CGRect, of total: CGFloat, floating: CGFloat, inset: CGFloat, room: CGFloat, wrap: Wrap, anchor: ChatAnchor, keeping: Bool, start: UUID?, share: CGFloat) -> Reading {
        var now = Place(seen: seen, total: total, floating: floating, inset: inset, room: room, wrap: wrap)
        now.start = start.flatMap { anchor.start(of: $0, share: share, in: seen.height) }
        now.tracked = anchor.track(read: seen.minY, height: seen.height, bottom: now.bottom, newest: now.newest, keeping: keeping)
        place.withLock { $0 = now }
        return Reading(
            nearNewest: now.nearNewest, below: now.below, placed: now.placed, nearOldest: now.nearOldest, height: now.height, floating: floating, anchor: now.tracked)
    }

    /// 滚动视图刚被挪了，露着的从 `y` 起：当场记下，不等下一次求值。同一拍里接着来的还当它在老地方，刚停住的又算贴着最新
    func moved(to y: CGFloat, by anchor: ChatAnchor) {
        let shift = anchor.shift(from: y)
        place.withLock { ($0.seen.origin.y, $0.tracked.shift) = (y, shift) }
    }

    /// 上一次定下的，底下一共空多高
    @MainActor var floating: CGFloat? { delivered?.floating }

    /// 此刻露着哪一片，与上一次定下的
    @MainActor func deliver(on floor: ChatFloor) -> (place: Place, before: Place?) {
        let place = now.settled(on: floor)
        defer { delivered = place }
        return (place, delivered)
    }

    /// 刚交出去的这一次填掉、留下了空白，连同它定下来。下一次从这里接着比：和读到的比的话，填掉的那一截又算一遍，
    /// 同一帧里接着又长一截时，末尾那几块被多推这么多，先跳开再走回来
    @MainActor func settles(on floor: ChatFloor) -> Place {
        let place = (delivered ?? now).settled(on: floor)
        delivered = place
        return place
    }
}
