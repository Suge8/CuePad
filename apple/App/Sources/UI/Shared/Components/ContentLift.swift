import SwiftUI

/// 对话停在哪：滚动视图的位置只由这里放，当场就到；画面从此刻看到的地方追上去（`ContentLift+Trail.swift`）。贴没贴着最新、↑ 的上一条是哪条都按滚动位置认，它从不停在半路。
@MainActor final class ContentLift {
    weak var probe: Probe?
    /// 跟着最新时该停在哪问它
    let offset = ChatOffset()
    /// 没跟着时他该在哪问它
    let anchor = ChatAnchor()
    /// 箭头照它显示
    let reading = ChatReading()
    let floor = ChatFloor()
    /// 滚动视图正由这里挪着；上一次知道它停在哪
    private var moving = false
    private var stood: CGFloat?
    /// 他自己往上滚开了多远，跟着最新的凭它认他走没走（`strays`）：几回加起来算（滚轮一格就是一回），画面离最新处只剩多远，最多就算多远。
    /// 没跟着时就是离最新处多远；跟上以后底下再长、我们为守住原处挪的都不算
    var strayed: CGFloat = 0
    /// 他滚起来了，松手还没办（`catchUp`）。手一离开，系统先报位置、后报滚完了：谁先到都由 `catchUp` 滑过去，不当场放回
    var gripped = false
    /// 带着动画变的那一下（`eases`）起步时滚动视图多高、停在哪
    private var ease: (height: CGFloat, y: CGFloat)?
    let still = NSHashTable<PlatformView>.weakObjects()
    var trailed = 0
    /// 归他了：滚起来、按住了他要去的那一趟（`false`），或离开最新处了（`true`）
    var taken: (_ leaves: Bool) -> Void = { _ in }

    /// 跟着最新：内容变了，滚动位置当场放到内容里的 `newest`，画面从屏上此刻画着的地方滑过去。`above`：正在读的在滚动视图里自己往下挪了多少——上面长出来的；顶上空着的填掉了，是负的。
    /// 滑多少按屏上画着的算，不按它自己往下挪了多少（`rising`）：系统会漏报读数，漏掉的那一截已经画在新位置上，照挪的滑就是整段沉下去又上来。
    /// 键盘升降时反过来：系统带着动画挪滚动位置，屏上画着的还在半路，那一段它自己走完，算进来就是先跳开再滑回来。
    func follow(to newest: CGFloat, above: CGFloat, rising: CGFloat, unveiled: CGFloat) {
        let y = max(0, newest) - top, drawn = window.map { ($0.presentation() ?? $0).bounds.minY }, told = mark.told
        let driven = window?.animationKeys()?.contains { $0.hasPrefix("bounds") } ?? false, way = y - (drawn ?? y) - told - above
        strayed = min(strayed, max(0, way - rising + behind()))
        rests(at: newest)
        move(to: bounded(newest))
        // Mac 上刚打开、第一帧还没画时没有层：位置照放，屏上还没有画着的可滑
        guard let drawn else { return }
        mark.told = y - drawn
        slide(by: driven ? rising : way, unveiled: unveiled)
    }

    var easing: Bool { ease != nil }

    /// 滚动视图自己变了要放回的那一处；没跟着最新的没有
    var rest: CGFloat? { anchor.keeping ? nil : offset.goal }

    /// 带着动画变的（点开一块、细节晚到、收起）：排版一步到位，滚动视图的高和里面的各处却一帧帧走过去，每一帧都走到同样的几成。
    /// 画面从此刻停的地方起，跟着它的高走到该停的那一处（`keep`）。当场跳到头的话，眼前的先窜出去、再一路退回来。
    func eases() {
        ease = shown.flatMap { shown in height.flatMap { abs(offset.full - $0) > 1 ? ($0, shown.minY) : nil } }
        if ease == nil { keep() }
    }

    /// 还没走完又来了不带动画的，内容高了 `taller`，该停的那一处挪了 `way`：起点跟着挪，剩下的照走
    func eases(past taller: CGFloat, by way: CGFloat) {
        ease = ease.map { ($0.height + taller, $0.y + way) }
        mark.told += way
    }

    /// 当场停在最新处，不滑；这一帧里接着来的也不滑。`newest`：刚留了空白、还没排出来的，算上它
    func stays(at newest: CGFloat? = nil) {
        mark.jump()
        strayed = 0
        rests(at: newest ?? offset.newest)
        move(to: bounded(offset.goal))
    }

    var mark: Mark { Mark(layer: probe.flatMap(layer)) }

    /// 正在读的在滚动视图里往下挪了 `height`（记在 `ChatAnchor.place` 里了）：直接改平台滚动视图的偏移跟过去，这一帧就画在原处，正滚着（触控板的惯性、滚轮、手指拖着）也接着从新的位置滚。
    /// 否决的方案：SwiftUI 的滚动位置（`ScrollPosition.scrollTo(y:)`）晚一次更新才用上，Mac 上正滚着时常被滚动盖掉：正在读的被推下去一整段，
    /// 离最早那头仍不到一屏、不再排开更早的，停在"更早的 N 条"上。
    func scroll(by height: CGFloat) {
        mark.told += height
        move(to: bounded(anchor.place))
    }

    /// 平台的滚动视图变了（内容长高收矮、可见区变高变矮）：不在该停的那一处就放回去。滚动位置只归这里和上面几处放，SwiftUI 的锚定一样都不用。
    /// 它总比读数晚一步：读数先报新高，内容的框后长；窗口改矮时先挪位置、后改框。还够不着时先停在它的底，长一截再放一截。
    func keep() {
        guard !scrolled else { return yields() }
        if gripped { catchUp() }
        // 他自己往上拨了一点点停在那里、底下没来新的（`short`），不拽回去：手一离开，系统什么都没变也报一次
        if rest != nil, !short, offset.left >= 0, let shown, abs(anchor.place - inside(shown.minY)) < 1 { return tells() }
        let place = rest ?? anchor.place
        move(to: eased(to: place) ?? bounded(place))
        // 放回了最新处，他该在的就是那里。不记的话还是平台刚才自己挪去的（改窗口大小），之后不跟了就停到那一处去
        if rest != nil, ease == nil, let shown { anchor.returned(to: inside(shown.minY)) }
    }

    /// 他正滚着：拉过了头的不按住。没跟着的守着原处；跟着最新的不拽回去，只把上面长出来、刚才够不着的那一截接着补上（`scroll`）
    private func yields() {
        let place = anchor.place, beyond = place > offset.bottom + 1 || place < min(0, offset.bottom) - 1
        guard let shown, !beyond, rest == nil || ease == nil && place > inside(shown.minY) else {
            rebase()
            return tells()
        }
        move(to: eased(to: place) ?? bounded(place))
    }

    /// 带着动画变的走到此刻，该停在滚动视图的哪；走完了的没有
    private func eased(to place: CGFloat) -> CGFloat? {
        guard let ease, let height else { return nil }
        let left = (offset.full - height) / (offset.full - ease.height)
        guard abs(offset.full - height) > 1, left > 0 else {
            self.ease = nil
            return nil
        }
        let to = max(-top, min(place, offset.bottom) - top)
        return to + (ease.y - to) * min(1, left)
    }

    /// 跟着最新、动画还在半路，他却伸手了：剩下的从他手底下此刻这一处接着走
    private func rebase() {
        guard ease != nil, rest != nil, let height, let shown else { return }
        ease = (height, shown.minY)
    }

    /// 滚动视图露着的那一片变了，不是这里挪的。位置没动的是可见区变高变矮、边距变了，照 `keep`；其余是他自己滚的。
    /// 平台自己裁到头尾的、跟着收短的底往回退的（`cut`）不算他滚的，内容长回来还回原处：有辅助功能客户端连着时它抢在这里前头裁，算成他滚的话开合一块画面先退到底、再滑回来。
    /// 跟着最新的只由他自己滚了多少认他走了（往上滚开够远，或往下过了从头看的那条的头一行），不看读数：内容正长着时读数早就越了线，他拖出去再远也没有下一次，松手被拽回底；
    /// 反过来，甩到了底、还在回弹时又来一截，读数一越线就当他走了，之后都不跟。
    func shifted() {
        guard !moving, let shown else { return }
        let was = stood ?? 0, way = shown.minY - was, cut = way < 0 && abs(shown.minY - bounded(.infinity)) < 1 || abs(shown.minY - bounded(anchor.place)) < 1
        stood = shown.minY
        guard scrolled || way != 0 && !cut else { return keep() }
        // 都按他动这一下之前的算：这一下就走开了的，之后「该在哪」归他，跟着最新时记的那一处会被当成欠他的。
        // 离最新处多远问内容（`offset`），不问滚动视图的底：它的高晚一步长到，那一拍里量出来是 0，他拨过的就全作废了
        let owed = owed(from: was), left = offset.left
        rebase()
        if scrolled {
            gripped = true
            // 都照他看到的算：正补滑着的，滚动位置早在终点，画面还落在后面
            let goal = bounded(offset.goal), behind = behind(), from = reached(was - behind), now = reached(shown.minY - behind)
            if rest == nil {
                strayed = max(0, goal - now)
            } else if now - goal > 1 {
                leaves()
            } else {
                strays(by: min(strayed, max(0, left + behind)) + from - now)
            }
        }
        if let ease, rest == nil {
            // 眼前的还在半路，他滚了多少就算多少
            self.ease = (ease.height, ease.y + way)
            anchor.scrolled(to: anchor.place + way, drifts: !scrolled)
        } else {
            anchor.scrolled(to: inside(shown.minY) + owed, drifts: !scrolled)
        }
        offset.moved(to: inside(shown.minY), by: anchor)
        tells()
    }

    /// 他从 `y` 滚起。上面刚长出来、滚动视图的高还没长到而够不着的那一截（`scroll`）照旧欠着，长到了接着补（`yields`）：按他此刻停的地方重记的话就没人补了，手底下的一下被推走
    private func owed(from y: CGFloat) -> CGFloat {
        guard scrolled, ease == nil, let height, offset.full - height > 1 else { return 0 }
        return max(0, anchor.owed(at: inside(y)))
    }

    /// 他自己往上滚开了 `far`：够远就是走了
    func strays(by far: CGFloat) {
        strayed = max(0, far)
        if rest != nil, strayed > ChatFollow.slack { leaves() }
    }

    /// 他离开最新处了，之后守着他停的地方
    private func leaves() {
        ease = nil
        taken(true)
    }

    /// 他在滚动视图的 `y` 接过去了
    func caught(at y: CGFloat) {
        ease = nil
        anchor.scrolled(to: inside(y))
        jump(to: y)
    }

    /// 去滚动视图的 `y`
    func jump(to y: CGFloat) {
        guard let shown else { return }
        mark.told += y - shown.minY
        move(to: y)
    }

    func rests(at place: CGFloat, for row: UUID? = nil) {
        ease = nil
        anchor.put(place, for: row)
    }

    /// 滚动视图停在 `y` 时露着的从内容的哪起。不满一屏的垫在底下，顶上空着的那截不是它的
    func inside(_ y: CGFloat) -> CGFloat { y + top + min(0, offset.bottom) }

    private func move(to y: CGFloat) {
        moving = true
        set(y)
        (moving, stood) = (false, shown?.minY)
        if let shown { offset.moved(to: inside(shown.minY), by: anchor) }
        tells()
    }

    /// 滚动视图到了 `y`，拉过了头的只算到头：不满一屏的往下拉不算滚开
    private func reached(_ y: CGFloat) -> CGFloat { bounded(y + top) }

    /// 箭头照滚动视图此刻真停在哪显示：放好、他滚过、内容变高变矮、重新排过，点箭头的那一刻，都在这里认一次。不看他要去哪，还没动身的不算到了；
    /// 也不只靠读数：系统一帧里第三次起的不送，正好是最后那次的话，到了底 ↓ 还一直留着，↑ 从旧的那一条往上找、点了只挪一小步。
    func tells() {
        guard let shown else { return }
        let away = bounded(.infinity) - reached(shown.minY) > ChatFollow.slack, edge = anchor.edge(inside(shown.minY))
        guard reading.away != away || reading.edge != edge else { return }
        if reading.away != away { reading.away = away }
        if reading.edge != edge { reading.edge = edge }
        // 写进去的那一下，系统常当场把排着队的更新跑完：里面又挪过、认过了，这里写的已经旧了，再认一次
        tells()
    }

    #if os(iOS)
    /// 手指一落下就停，同系统的滚动：SwiftUI 的滚动状态要等拖起来才报，之前那一下画面还从手底下滑过去。
    /// 只管去某一处的、补滑的。末尾长出来的（`slide`）等他拖起来才停：出字时它几乎一直在走，按一下就停的话点什么都点不着，不知不觉也不再跟着最新。
    lazy var finger = Finger(on: self)

    /// 此刻就在系统的动画里（键盘升降的那次更新）：这次更新里放过去的、排出来的都由它带着走，再添一段就叠了两遍，整段先往回掉一个键盘那么高
    var carried: Bool { UIView.inheritedAnimationDuration > 0 }

    /// 露着的那一片在内容里的位置，连同页头、回复框底下的
    var shown: CGRect? { scrollView?.bounds }
    private var window: CALayer? { scrollView?.layer }
    private var top: CGFloat { scrollView?.adjustedContentInset.top ?? 0 }
    /// 滚动视图里的内容此刻多高：带着动画变时一帧帧到位
    private var height: CGFloat? { scrollView?.contentSize.height }

    /// 内容里的 `y` 停在可见区上沿时的偏移，到头为止
    func bounded(_ y: CGFloat) -> CGFloat {
        guard let scroll = scrollView else { return 0 }
        return max(-top, min(y - top, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height))
    }

    /// 横着的一起放：两侧的边变了（侧栏、Cue 开合），系统按差多少把横着的也挪一截，几下之后整段滑出去
    private func set(_ y: CGFloat) {
        guard let scroll = scrollView else { return }
        scroll.contentOffset = CGPoint(x: -scroll.adjustedContentInset.left, y: y)
    }

    /// 他正滚着：手指拖着、惯性，与点状态栏回顶、旁白翻页；按住了正滑着的画面也算。手指只是搁着不算
    var scrolled: Bool { finger.holds || scrollView.map { $0.isDragging || $0.isDecelerating || $0.isScrollAnimating } ?? false }

    /// 手指甩出去的惯性当场停下。Mac 上没有叫停它的口子（惯性在系统自己的线程里走，事件也拦不到），等它走完。
    func stopCoasting() { scrollView?.stopScrollingAndZooming() }

    var scrollView: UIScrollView? {
        var view = probe?.superview
        while let current = view, !(current is UIScrollView) { view = current.superview }
        return view as? UIScrollView
    }

    var content: UIView? { sequence(first: probe, next: \.?.superview).first { $0?.superview is UIScrollView } ?? nil }
    #else
    var content: NSView? { probe?.enclosingScrollView?.documentView }
    var carried: Bool { false }

    /// 露着的那一片在内容里的位置，连同页头底下的
    var shown: CGRect? { probe?.enclosingScrollView?.contentView.bounds }
    private var window: CALayer? { probe?.enclosingScrollView?.contentView.layer }
    private var top: CGFloat { probe?.enclosingScrollView?.contentInsets.top ?? 0 }
    /// 滚动视图里的内容此刻多高：带着动画变时一帧帧到位
    private var height: CGFloat? { content?.frame.height }

    /// 内容里的 `y` 停在可见区上沿时的偏移，到头为止
    func bounded(_ y: CGFloat) -> CGFloat {
        guard let scroll = probe?.enclosingScrollView, let document = scroll.documentView else { return 0 }
        return max(-top, min(y - top, document.frame.height + scroll.contentInsets.bottom - scroll.contentView.bounds.height))
    }

    /// 对齐到像素（iOS 的滚动视图自己会）：停在两个像素中间，字是糊的
    private func set(_ y: CGFloat) {
        guard let scroll = probe?.enclosingScrollView else { return }
        let scale = scroll.window?.backingScaleFactor ?? 1
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: (y * scale).rounded() / scale))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    var scrolled: Bool { probe?.scrolled ?? false }

    func stopCoasting() {}
    #endif
}
