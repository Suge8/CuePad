import SwiftUI

/// 内容变了之后画面停在哪、怎么过去。都在内容自己的坐标里量：露着的那一片（可见区，不算滚动区的边）的上沿在内容的哪；不满一屏时它在内容上面，是负的。
/// 在内容上读（`onGeometryChange`），不在滚动区上读（`onScrollGeometryChange`）：不满一屏时内容长高，滚动区那边一点没变，不会再报。
extension ChatScroll {
    /// 他在看、和 iCloud 也对完了，滚动视图又真停在该停的那一处，这一趟才算停好。只凭放过一次不行：它的高还没长到时够不着
    func land() { if looked, !holding, offset.placed { follow.wrappedValue.land(on: offset.below ? follow.wrappedValue.start(start) : nil) } }

    /// 内容变了，排版已经定下来、这一帧还没画出去：画面停在哪，怎么从此刻看到的地方过去。
    func take() {
        defer { lift.tells() }
        if follow.wrappedValue.arrival != .owed, offset.passes(anchor.place) {
            follow.wrappedValue.pass(start)
            offset.pass()
        }
        let (place, before) = offset.deliver()
        // 水滴来去常和一条新的同一拍到：那一条先填掉的空白上次就算过了，不能再算成水滴让出的
        let last = before.map { $0.room == place.room ? $0 : $0.floating(bottomPadding(place.container, over: $0.inset)) } ?? place
        // 滚动视图刚建好时在顶上，哪也没去过：不管之后跟不跟，先停在最新处
        if before == nil { lift.stays() }
        if before?.start != nil, place.start == nil { follow.wrappedValue.unstand() }
        // 之前离满一屏还差多少（满了是负的）：整段贴着底，顶上空着这么多。长出来的先填它，整段自己往上挪；填满了才滚得动
        let short = place.container - last.height - last.floating, spare = max(0, short), taller = place.height - last.height
        let glides = last.wrap == place.wrap
        // 正滑过去时出发的那一处还露着，不换成空白
        let reading = lift.reading, onScreen = lift.travels ? reading.onScreen.union(place.tracked.onScreen) : place.tracked.onScreen
        if onScreen != reading.onScreen { reading.onScreen = onScreen }
        // 他正滚着的不拽回最新处。问滚动视图自己，不等 `onScrollPhaseChange` 报：滚起来的头一下它排在这次读数后面，
        // 滚轮拨得快、甩得急时一下就越过 `slack`，下下都被拽回来，往上怎么都滚不动
        let scrolling = lift.scrolled, following = follow.wrappedValue.pinned && !scrolling
        let (moved, keeps, gone, unveiled) = anchor.take()
        if follow.wrappedValue.prepending, taller > 0 {
            // 上面排开的一批到了。离最早那头还近不近当场定，再排哪一批不看之后的读数来得早晚：没贴着最新时按跟过正在读的那一条之后的位置
            // （读数已按它算）；贴着最新时正在读的就是最新处，停回新的最新处（打开时顶栏边距刚生效、系统把偏移放回了顶上，读数也不在最新处）
            if following {
                lift.stays()
                follow.wrappedValue.prepended(nearOldest: place.end < place.container)
                return
            }
            follow.wrappedValue.prepended(nearOldest: place.nearOldest)
        }
        // 滑多少、留多少只算正在读的往下长出、收走的。上面的（图晚一步显出来、离屏空白换成真的、钮在底边的折叠朝上长）眼前没动过：
        // 按总高算的话，上面矮了多少就在底下垫多高的空白，矮得多时整栏被顶出屏幕。两个数各自取整，差一点不算
        // 正在出的字多露的（`unveiled`）是逐帧匀着长的，不取整、也不滑：画面当场跟着它走
        let tail = taller - moved - unveiled, come = abs(tail) <= 1 ? 0 : tail, grown = come + unveiled
        let eased = anchor.eased && taller != 0
        // 水滴让出的高变了多少
        let hung = place.room == last.room ? 0 : place.floating - last.floating
        // 长出来的、水滴让出的那一截由上滑带着走（`ContentLift.follow`），这里只管收走的、不带着滑的
        if following, come <= 0 { lift.retarget(by: place.newest - last.newest - hung) }
        var next = follow.wrappedValue
        // 还没停好的（刚打开、回来了）：停在哪头一次量完就定了，不等滚动视图真放过去
        let arriving = next.arrival == .owed
        // 算用户滚走的只有偏移真的挪了的那次：手指按着、甩着的期间可见区变高矮（键盘）、内容边距变了（草稿、卡片变高），离最新处也会越线，那不是用户滚的。跟着最新的他走没走由 `ContentLift.shifted` 认
        next.scrolled(
            atNewest: place.nearNewest || following, on: place.below && (place.near || arriving) ? follow.wrappedValue.start(start) : nil, nearOldest: place.nearOldest,
            byUser: scrolling && !follow.wrappedValue.pinned && before?.scrolled != place.scrolled)
        // 带着动画长的是这一页自己的，不是对来的。他正滚着的不攒：攒下就不归最新处管了，之后滚开多远都没人认他走了，对完把他拉回来；停手时他还没走的，一次滑过去
        if next.following, come > 0, !eased, !scrolling { next.deferGrowth(holding: holding) }
        // 跟着它变的（回复框收成胶囊、页头让开）头一帧就是停好的样子，不在他眼前换
        if next != follow.wrappedValue { if arriving { withTransaction(\.disablesAnimations, true) { follow.wrappedValue = next } } else { follow.wrappedValue = next } }
        // 不归最新处的规则管的，正在读的挪了多少就跟过去多少。刚不归它管的那一次也是：排版还是照归它管时记的（`keeps` 是假），滚动视图的高却这就要变，等不到下一次排版
        let holds = keeps || !following || !next.pinned
        if !next.pinned { anchor.keeps() }
        land()
        // 底在哪，连同已经定了、还没排出来的留白；水滴刚让出的不在内，它自己下一次读数到（`hung`）
        let bottom = place.bottom + bottomPadding(place.container, over: place.inset) - place.floating
        // 带着动画变的，和它还没走完时又来的：滚动视图的高还在半路，不动留白。留白一下就扣掉、添上，整段先跳一截再回来
        if eased || lift.easing {
            let from = anchor.place
            if holds { anchor.ends(at: bottom) } else { anchor.put(min(bottom, place.start ?? .infinity)) }
            if eased { return lift.eases() }
            let way = anchor.place - from, slid = holds ? max(0, min(grown, short - moved)) : place.newest - last.newest - moved
            lift.eases(past: place.total - last.total, by: moved + way)
            if glides {
                lift.slide(by: slid, unveiled: unveiled)
                lift.push(by: grown - slid)
            }
            return
        }
        if holds, moved != 0 { lift.scroll(by: spare > 0 ? max(0, moved - spare) : moved) }
        // 底下收走的，他该在的那一处越过新的底多少就留多少空白：跟不跟着，眼前的都不动。正在读的那一处自己没了的不留，停到新的底
        let past = min(-grown, anchor.place - bottom), blank = past > 0 && glides && !gone ? past : 0
        if blank > 0 { keep(blank) }
        anchor.ends(at: bottom + blank)
        let rising = fill(grown)
        guard following, !next.deferred else {
            // 没在跟着：画面留在原处，长出来的在底下。只有顶上空着的那截照样先填，整段滑上去
            let slid = max(0, min(rising, short - moved))
            if glides {
                lift.slide(by: slid, unveiled: unveiled)
                lift.push(by: grown - slid)
            }
            return lift.keep()
        }
        if hung != 0, follow.wrappedValue.arrival != .owed { lift.mark.unjump() }
        // 填进留白的、收走了留成空白的那一截，底下跟着收掉、添上同样高
        let newest = min(bottom + blank - (grown - rising), place.start ?? .infinity)
        // 内容长了多少减去该停的那一处挪了多少，两样都和上次交出去的比：不按屏上画着的，漏报过读数时那里早就在新位置上了
        if glides, grown != 0 || hung != 0 { lift.push(by: moved + grown - (newest - last.newest)) }
        // 新内容、正在说的话在下面长出来：跟到新的最新处，整段滑上去。最新处自己挪了（回复框长高收矮、可见区变了、上面的变了），或系统把画面挪远了：直接放到最新处
        // 水滴来了、走了，让出的高（`hung`）也算：同是末尾那一头变的。上面同一次长出来的（`moved`）、这一帧里已经安排往下走的（`told`：滚动视图的高还没长到，位置挪不过去）不算离远了
        if glides, grown > 0 || hung != 0 || grown == 0 && moved != 0, place.nearNewest || place.end - place.read <= max(0, moved) + grown + hung + max(0, lift.mark.told) + ChatFollow.slack {
            // 底下长了多少，该停的那一处就往下挪多少；停在那一条的头一行上的，底下再长也不挪
            let rises = newest == place.start ? newest - last.newest - moved : rising + hung
            // 顶上空着的少了多少，正在读的就自己往上挪了多少
            lift.follow(to: newest, above: moved + max(0, -newest) - spare, rising: rises, unveiled: unveiled)
        } else if !place.near || before?.end != place.end {
            lift.stays(at: newest)
        }
    }
}
