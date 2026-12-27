import Synchronization
import SwiftUI

/// 内容变了之后画面停在哪、怎么过去。都在内容自己的坐标里量：露着的那一片（可见区，不算滚动区的边）的上沿在内容的哪；不满一屏时它在内容上面，是负的。
/// 在内容上读（`onGeometryChange`），不在滚动区上读（`onScrollGeometryChange`）：不满一屏时内容长高，滚动区那边一点没变，不会再报。
extension ChatScroll {
    /// 内容变了，排版已经定下来、这一帧还没画出去：画面停在哪，怎么从此刻看到的地方过去。
    func take(_ reading: Reading, _ reader: ScrollViewProxy) {
        #if os(iOS)
        if reading.sideways != 0 { lift.level(by: reading.sideways) }
        #endif
        let place = offset.now, before = offset.deliver(reading), last = before?.reading ?? reading
        // 打开时停在底部是系统按 `initialOffset` 放的。没经它滚过它就一直当作刚打开，内容每长一次再放一次：在上面看着的、先不跟的都被拽到底。头一次读数就经它滚一下，之后都归这里
        if before == nil { toEnd(reader) }
        // 之前离满一屏还差多少：整段贴着底，顶上空着这么多。长出来的先填它，整段自己往上挪；填满了才滚得动
        let spare = max(0, place.container - last.height - last.floating), taller = reading.height - last.height
        // 钮在底边的折叠在开合（`RisingFold`）：这一段的高不是在末尾长出来的，它底下的留在原处，不滑、不留白。
        // 贴着最新时底边锚定已经做到；没贴着时系统的底边锚定不管，每帧把偏移跟上变的那一截
        let unfolding = follow.wrappedValue.growsUp
        if unfolding, !pinned, taller != 0 { lift.scroll(by: taller - spare) }
        let glides = before?.place.wrap == place.wrap
        // 正滑过去时出发的那一处还露着，不换成空白
        let onScreen = lift.travels ? self.onScreen.union(reading.anchor.onScreen) : reading.anchor.onScreen
        if onScreen != self.onScreen { self.onScreen = onScreen }
        if self.reading.above != reading.anchor.above { self.reading.above = reading.anchor.above }
        let (moved, follows) = anchor.take()
        if follows, moved != 0 { lift.scroll(by: moved - spare) }
        if follow.wrappedValue.prepending, taller > 0 {
            // 上面排开的一批到了。离最早那头还近不近当场定，再排哪一批不看之后的读数来得早晚：没贴着最新时按跟过正在读的那一条之后的位置
            // （读数已按它算）；贴着最新时正在读的就是最新处，停回新的最新处（打开时顶栏边距刚生效、系统把偏移放回了顶上，读数也不在最新处）
            if follow.wrappedValue.following {
                toEnd(reader)
                settle(reader, animated: false)
                follow.wrappedValue.prepended(nearOldest: place.end < place.container)
                return
            }
            follow.wrappedValue.prepended(nearOldest: reading.nearOldest)
        }
        // 滑多少、留多少只算正在读的往下长出、收走的。上面的（图晚一步显出来、离屏空白换成真的）眼前没动过：
        // 按总高算的话，上面矮了多少就在底下垫多高的空白，矮得多时整栏被顶出屏幕。两个数各自取整，差一点不算
        let tail = taller - moved, grown = unfolding || abs(tail) <= 1 ? 0 : tail
        // 滚起来的头一下，"他在滚"（`onScrollPhaseChange`）排在这次读数后面才报。只等它的话这一下先被当成系统挪走的、拽回最新处：
        // 滚轮拨得快、甩得急时一下就越过 `slack`，下下都被拽回来，往上怎么都滚不动
        let scrolling = follow.wrappedValue.scrolling || lift.scrolled, following = follow.wrappedValue.following && !scrolling
        // 带着动画变的（点开一块、细节晚到、收起）系统一帧帧挪，这里不滑，也不动留白：留白一下就扣掉、添上，高却才开始变，整段先跳一截再回来
        let stood = lift.height ?? 0
        let eased = anchor.eased && taller != 0, easing = offset.easing && abs(stood - max(place.container, last.height + last.floating)) > 1
        offset.easing = eased || easing
        // 跟着最新时它还没挪完、画面又正贴着底：它带着画面一起走，这时来的只管滑，碰留白会把它停在半路（iPhone）。没贴着底的它不管，照平常放
        let carried = easing && following && stood > place.container + 1 && lift.room <= 1, rising = eased || carried ? grown : fill(grown)
        var next = follow.wrappedValue
        // 算用户滚走的只有偏移真的挪了的那次：手指按着、甩着的期间可见区变高矮（键盘、输入框随贴底状态收起与展开）、内容边距变了，
        // 离最新处也会越线，那不是用户滚的。算进去的话贴底状态改了回复框，回复框又改回可见区，一次排版里来回翻、永不收敛，主线程卡死
        next.scrolled(atNewest: reading.nearNewest || following, nearOldest: reading.nearOldest, byUser: scrolling && before?.place.scrolled != place.scrolled)
        let defers = following && grown > 0 && next.deferGrowth(holding: holding)
        if next != follow.wrappedValue { follow.wrappedValue = next }
        // 它挪的时候管不管位置，看那一刻满没满一屏、贴没贴着底，又没有回报：到头了核对一次
        if eased { return settle(reader, after: Motion.Glide.duration) }
        // 底下收走的，画面越过新的底多少就留多少空白：跟不跟着，眼前的都不动。它还在挪时此刻的底比挪完的高或低，按越过得多的那个
        let past = min(-grown, max(place.scrolled - spare - place.end, -grown - lift.room))
        if past > 0, glides, !carried { keep(past) }
        guard following, !defers else {
            // 没在跟着：画面留在原处，长出来的在底下。只有顶上空着的那截照样先填，整段滑上去
            if glides, grown > 0 { lift.slide(by: min(rising, max(0, spare - moved))) }
            return
        }
        // 新内容、正在说的话在下面长出来：跟到新的最新处，整段滑上去。
        // 贴着最新却离最新处远了（系统挪的：栏的高度第一次加进内容边距时它把偏移放回顶上）、回复框长高了：直接补滚过去。在读数里补（布局定下来之后）。
        // 回复框长高不等离远了才补：Mac 打开会话时回复框比占位高，读数已报在底、画面与点按却还停在原处，最后一行压在回复框下、选不中；
        // 内容或浮着的那块变矮（回复框上的问题卡答掉后让出的高一下收起、一格收起）、偏移已越过最新处时也补回去：iOS 的滚动区不一定自己退回来，
        // 底下空着一截，矮得多时整屏空白。只认变矮：发出一句的那一拍里有一次读数的可见区还没算上两行的输入框，
        // 按"越过了"补回的话对话先掉下去再滑上来
        let shrank = taller < 0 || reading.floating < last.floating, viewShrank = before.map { place.container < $0.place.container } ?? false
        if !Self.followsKeyboard, viewShrank, !next.deferred {
            // 窗口变矮（Mac）：读数报已停在新的最新处，画面却隔一次就有一次还在原处（实测 27.3），最后几行压在回复框下
            toEnd(reader)
            settle(reader)
        } else if carried {
            if glides { lift.slide(by: rising) }
        } else if grown > 0 || grown == 0 && moved != 0, reading.nearNewest || place.end - place.read <= grown + ChatFollow.slack {
            // 填进留白的那一截，底下跟着收掉同样高。顶上空着的少了多少，正在读的就自己往上挪了多少
            let newest = place.newest - (grown - rising)
            lift.follow(to: newest, above: moved + max(0, -newest) - spare, rising: rising, glides: glides)
        } else if Self.followsKeyboard, viewShrank, grown == 0 {
            // 可见区从底下变矮、内容没变：键盘升起来了（系统先把它算进内容边距，键盘才开始升）。整段滑上去，
            // 对话与键盘、回复框一起走；当下补滚的话整段对话先一下跳到终点，键盘与回复框还在半路
            slide()
        } else if (!reading.nearNewest && !next.deferred) || reading.floating > last.floating || (shrank && place.read > place.end) {
            toEnd(reader)
            settle(reader)
        }
    }

    /// 同样的内容折成多少行由这几样定。它们变了，内容变高变矮是整段重新折行，不是末尾长出来或收走了什么：不滑，也不替它留白
    nonisolated struct Wrap: Equatable {
        var width: CGFloat = 0
        var size = DynamicTypeSize.large
        var weight: LegibilityWeight?
    }

    /// 只在读数变了时交给 action，滚动时每帧不碰页面的状态；所以可见区自己的尺寸与位置（每帧都变）只记在 `ScrollOffset`，不进读数。
    /// 系统一帧里连着交几次时丢掉第三次起的（推入页面、App 刚打开时要排好几遍）。系统挪走了偏移时越线变了照样会来（`nearNewest`）。
    nonisolated struct Reading: Equatable {
        var nearNewest: Bool
        var nearOldest: Bool
        var height: CGFloat
        var floating: CGFloat
        var anchor: ChatAnchor.Tracked
        /// 可见区横着偏开了多少（对话只竖着滚，应当总是 0）
        var sideways: CGFloat
    }

    /// 最近一次求值时露着哪一片（求值不保证在主线程，同 `ChatAnchor`，所以带锁），与上一次交给 action 的
    nonisolated final class ScrollOffset: Sendable {
        struct Place {
            /// 露着的那一片，与内容多高
            var seen = CGRect.zero
            var total: CGFloat = 0
            /// 够不够近，算贴着最新：只在这里判
            var near = true
            var wrap = Wrap()
            /// 停在最新处时露着的从哪起
            var newest: CGFloat { total - seen.height }
            var end: CGFloat { newest.rounded() }
            var read: CGFloat { seen.minY.rounded() }
            var container: CGFloat { seen.height.rounded() }
            /// 滚动视图滚了多远：顶上空着的那截不是滚出来的
            var scrolled: CGFloat { read - min(0, end) }
        }

        private let place = Mutex(Place())
        /// 带着动画变的那次，系统还在一帧帧挪
        @MainActor var easing = false
        /// 不用 action 给的旧值：那是上一次求值，中间几次变化（打开时排开更早的一段）可能求了值却没调 action，拿它比内容变没变高会漏掉。
        @MainActor private var delivered: (reading: Reading, place: Place)?

        var now: Place {
            get { place.withLock { $0 } }
            set { place.withLock { $0 = newValue } }
        }
        var read: CGFloat { now.read }
        var end: CGFloat { now.end }
        var near: Bool { now.near }
        var container: CGFloat { now.container }

        @MainActor func deliver(_ reading: Reading) -> (reading: Reading, place: Place)? {
            defer { delivered = (reading, now) }
            return delivered
        }
    }
}
