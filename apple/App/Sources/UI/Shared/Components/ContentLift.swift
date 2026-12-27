import QuartzCore
import SwiftUI
#if os(iOS)
import UIKit.UIGestureRecognizerSubclass
#endif

/// 对话怎么挪：滚动位置当场就到，画面从此刻看到的地方追上去，由渲染端走。贴没贴着最新、↑ 的上一条是哪条都按滚动位置认，它从不停在半路：
/// 连着点、途中又长出内容都从终点接着算，不会弹回上一次要去的地方。两种追法：末尾长出来的（`slide`），去某一处的（`travel`）；曲线与时长都是 `Motion.Glide`。
/// 每次只添一段，不改正走着的：叠加（`additive`）、各用各的键、从这次更新上屏那一刻起算。几段相加，屏上的位置与快慢都接得上，主线程忙、提交晚了也一样。
/// 否决的方案：SwiftUI 带动画的滚动（`withAnimation` 里 `scrollTo`）——每帧要主线程更新、把路过的都真排一遍，忙时只画出几帧；滑到一半读数报的都是路过的位置，
/// 又没有可靠的"滑完了"，"回到最新"停在半路、连着跳弹回去、半路伸手被拽走都出在这里。
/// 半路又点时把正走着的换成从此刻的位置与快慢接着走的一段——算好到上屏之间旧的还在走，主线程忙时隔一两百毫秒，屏上就是一跳。
@MainActor final class ContentLift {
    weak var probe: Probe?
    private let still = NSHashTable<PlatformView>.weakObjects()
    private var trailed = 0
    /// 手按住了正滑着的画面（`true`）、没拖就放开了（`false`）。只有触屏
    var grabbed: (Bool) -> Void = { _ in }

    /// 跟着最新：内容变了，滚动位置当场放到最新处 `y`，画面从屏上此刻画着的地方滑过去。`above`：其中上面长出来的，正在读的跟着它一起往下挪了，眼前没动过。
    /// 不等系统按底边锚定去放：一帧里接连排了两遍时它有时只改了读数、没动滚动视图，末尾那一截压在回复框底下，到下一次长高才一步跳上来。
    /// 滑多少按屏上画着的算，不按长高了多少：系统会漏报读数，漏掉的那一截已经画在新位置上，照长高的滑就是整段沉下去又上来。
    func follow(to y: CGFloat, above: CGFloat, glides: Bool) {
        guard let content, let drawn else { return }
        unseen = (drawn, unseen.drawn == drawn ? unseen.above + above : above)
        let added = trails().values.filter { $0.beginTime == 0 }.reduce(0) { $0 + ($1.fromValue as? CGFloat ?? 0) }
        let way = y - drawn - unseen.above - down(added, in: content)
        stand(at: y)
        if glides { slide(by: way) }
    }

    /// 屏上画着的滚动位置。这一帧里改了的、添上的（还没有起始时刻）要等提交才算
    private var drawn: CGFloat? { window.map { ($0.presentation() ?? $0).bounds.minY } }
    /// 屏上还画着这个位置时，上面一共长了多少：一帧里会报两次
    private var unseen: (drawn: CGFloat, above: CGFloat) = (.nan, 0)

    /// 贴着最新、内容在末尾长出来时整段从原处滑上去。
    /// 留在原处的那几块（`Unlifted`：在跑时的角色）在同一次提交里加一段反着的：两段都由渲染端按同一个时钟走，每一帧正好抵掉。
    /// 否决的方案：那一块用 SwiftUI 的动画反着挪——它按主线程这次更新开始的时刻起算，整段上滑按提交的时刻起算，新的一条到的那一拍主线程正忙，
    /// 两条曲线错开几十毫秒，那一块先被带下去一截再回来。
    func slide(by height: CGFloat) {
        guard height > 0, !Motion.reduced, let content, let shown else { return }
        let duration = Motion.Glide.duration(screens: height / shown.height)
        for (view, height) in [(content, height)] + still.allObjects.map({ ($0, -height) }) { trail(height, over: duration, in: view, as: .slide) }
    }

    func hold(_ view: PlatformView, still holds: Bool) {
        if holds { still.add(view) } else { still.remove(view) }
    }

    /// 去内容里的 `y`（停在可见区上沿，滚不到那么远就到头）。
    /// 滑过的地方不能露出离屏的空白（`ChatSegments`），太远的也不必一路画出来：出发与到达两头各只走真排着的那一截，连不上的中间一段在走得最快的那一刻略过，看不出断。
    func travel(to y: CGFloat, over anchor: ChatAnchor, glides: Bool = true) {
        guard let content, let shown else { return }
        let to = bounded(y)
        guard abs(to - shown.minY) > 0.5 else { return }
        if glides, !Motion.reduced {
            // 上一趟要略过的那一截还没略过：画面仍在它前面，从那里走。照滚动位置算的话先闪去上一趟的那头，再被拉回来
            let from = shown.minY - unskip(), way = to - from, down = way > 0, sign: CGFloat = down ? 1 : -1
            let reach = min(abs(way), Motion.Glide.reach * shown.height), ahead = anchor.real(from: down ? from + shown.height : from, down: down)
            // 上一趟还没走完的，到了那头画面仍落在后面那么多
            let back = max(0, anchor.real(from: down ? to : to + shown.height, down: !down) - max(0, sign * behind()))
            let arriving = min(back, max(reach * (1 - Motion.Glide.fastest), reach - ahead)), leaving = min(ahead, reach - arriving), seen = leaving + arriving
            if seen >= 1 {
                let duration = Motion.Glide.duration(screens: seen / shown.height), skipped = sign * (abs(way) - seen)
                trail(sign * seen, over: duration, in: content, as: .travel)
                if skipped != 0, leaving > 0 { trail(skipped, to: skipped, over: duration * Motion.Glide.time(passing: leaving / seen), in: content, as: .skip) }
            }
        } else {
            arrive()
        }
        #if os(iOS)
        if finger.view !== scrollView { scrollView?.addGestureRecognizer(finger) }
        #endif
        place(at: to)
    }

    /// 撤掉还没略过的那一截，返回有多长（往下为正）。它一直不动，换掉它不看提交早晚；下一帧就到时候的留着：提交上屏时渲染端已经略过了。
    private func unskip() -> CGFloat {
        guard let content, let layer = layer(of: content) else { return 0 }
        let soon = layer.convertTime(CACurrentMediaTime() + frame, from: nil)
        return down(trails([.skip]).reduce(0) { sum, trail in
            guard trail.value.beginTime == 0 || soon < trail.value.beginTime + trail.value.duration, let height = trail.value.toValue as? CGFloat else { return sum }
            layer.removeAnimation(forKey: trail.key)
            return sum + height
        }, in: content)
    }

    /// 他伸手接过去：画面停在此刻看到的地方，从这里跟手。提交上屏还要一帧，渲染端这一帧里仍在走，停在它走到的地方。
    /// 留在原处的那几块（`Unlifted`）反着的那段照走完：跟着停的话它一下掉到末尾。
    /// 先记下他在滚（`ChatFollow.steer`）再叫它：一挪读数当场就来，没记下的话这一下当成系统挪走的，又拽回最新处。
    func halt() {
        guard let shown, !trails().isEmpty else { return }
        let y = shown.minY - behind(ahead: frame)
        arrive()
        place(at: y)
    }

    private var frame: TimeInterval { (probe?.window?.screen).map { 1 / Double($0.maximumFramesPerSecond) } ?? 0 }

    var travels: Bool { !trails([.travel]).isEmpty }

    /// 末尾长出来的、去某一处的、去某一处时等着略过的那一截
    private enum Trail: String, CaseIterable { case slide, travel, skip }

    /// 正走着哪几段。渲染端走完就把动画摘掉，只看层上还挂着的，不另记、不另定时。
    private func trails(_ kinds: [Trail] = Trail.allCases) -> [String: CABasicAnimation] {
        guard let content, let layer = layer(of: content) else { return [:] }
        let keys = layer.animationKeys()?.filter { key in kinds.contains { key.hasPrefix($0.rawValue) } } ?? []
        return keys.reduce(into: [:]) { $0[$1] = layer.animation(forKey: $1) as? CABasicAnimation }
    }

    /// 画面落在滚动位置后面多远，往下走为正。
    private func behind(ahead: TimeInterval = 0) -> CGFloat {
        guard let content, let layer = layer(of: content) else { return 0 }
        let now = layer.convertTime(CACurrentMediaTime() + ahead, from: nil)
        return down(trails().values.reduce(0) { sum, trail in
            // 加上之后、提交之前没有起始时刻
            let part = trail.beginTime == 0 ? 0 : (now - trail.beginTime) / trail.duration
            guard part < 1, let from = trail.fromValue as? CGFloat, let to = trail.toValue as? CGFloat else { return sum }
            return sum + from + (to - from) * Motion.Glide.path.value(at: part)
        }, in: content)
    }

    private func arrive() {
        guard let content, let layer = layer(of: content) else { return }
        for key in trails().keys { layer.removeAnimation(forKey: key) }
    }

    /// 添一段：画面从落在后面 `from` 走到落在后面 `to`。
    private func trail(_ from: CGFloat, to: CGFloat = 0, over duration: TimeInterval, in view: PlatformView, as kind: Trail) {
        let trail = CABasicAnimation(keyPath: "transform.translation.y")
        trail.fromValue = down(from, in: view)
        trail.toValue = down(to, in: view)
        trail.isAdditive = true
        trail.duration = duration
        trail.timingFunction = Motion.Glide.timing
        trail.preferredFrameRateRange = Motion.Glide.frames
        trailed += 1
        layer(of: view)?.add(trail, forKey: "\(kind.rawValue).\(trailed)")
    }

    private func layer(of view: PlatformView) -> CALayer? { view.layer }

    private func down(_ height: CGFloat, in view: PlatformView) -> CGFloat {
        #if os(macOS)
        // 平移在这一层的上一层里算（内容的上一层是滚动区的裁剪视图）：它跟着内容翻转（SwiftUI 的滚动区是），y 就朝下。
        // 当成 Mac 的层一律 y 朝上的话方向反了：新到的一条插进来时整段先多窜上去一截、再往下落回终位。
        if view.superview?.isFlipped == false { return -height }
        #endif
        return height
    }

    /// 直接改平台滚动视图的偏移，在内容变高的这次更新里生效、这一帧就画在原处，正滚着（触控板的惯性、滚轮、手指拖着）也接着从新的位置滚。
    /// 否决的方案：SwiftUI 的滚动位置（`ScrollPosition.scrollTo(y:)`）晚一次更新才用上，Mac 上正滚着时常被滚动盖掉：正在读的被推下去一整段，
    /// 离最早那头仍不到一屏、不再排开更早的，停在"更早的 N 条"上；按底边锚定（`defaultScrollAnchor(_:for: .sizeChanges)`）正滚着时系统不管。
    func scroll(by height: CGFloat) {
        if let shown { stand(at: shown.minY + height) }
    }

    private func stand(at y: CGFloat) {
        guard let shown, abs(shown.minY - y) > 0.5 else { return }
        #if os(iOS)
        place(at: y)
        #else
        guard let scroll = probe?.enclosingScrollView, let document = scroll.documentView else { return }
        place(at: y)
        owe(NSPoint(x: shown.minX, y: y), in: scroll, document: document)
        #endif
    }

    #if os(macOS)
    /// 等文档长上来的那次登记：换一次就注销上一次，这一层没了（页关了、文档一直没长到）跟着注销。
    private var owed: (any NSObjectProtocol)? {
        didSet { oldValue.map(NotificationCenter.default.removeObserver) }
    }

    isolated deinit { owed.map(NotificationCenter.default.removeObserver) }

    /// 内容变高时 SwiftUI 的读数先报新高，文档视图的框晚一步才长：这时挪过去的偏移越过了旧文档的底，下一次排版被裁回旧底
    /// （改窄、读的地方离最新不到一屏时，正在读的那一行被一下推出去上千点）。所以越过了的那次，等文档长到够得着再挪一次；
    /// 其间偏移已不在被裁到的那一处（用户滚走了）就不挪。
    private func owe(_ target: NSPoint, in scroll: NSScrollView, document: NSView) {
        owed = nil
        let clip = scroll.contentView
        let clamped = clip.constrainBoundsRect(NSRect(origin: target, size: clip.bounds.size)).origin.y
        guard clamped < target.y else { return }
        document.postsFrameChangedNotifications = true
        owed = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: document, queue: .main) { [weak self, weak scroll] _ in
            MainActor.assumeIsolated {
                guard let self, let scroll else { return }
                let clip = scroll.contentView
                guard clip.constrainBoundsRect(NSRect(origin: target, size: clip.bounds.size)).origin.y >= target.y else { return }
                self.owed = nil
                guard abs(clip.bounds.origin.y - clamped) < 1 else { return }
                clip.scroll(to: target)
                scroll.reflectScrolledClipView(clip)
            }
        }
    }
    #endif

    #if os(iOS)
    /// 手指一落下就停，同系统的滚动：SwiftUI 的滚动状态要等拖起来才报，之前那一下画面还从手底下滑过去。
    /// 只管去某一处的那种。末尾长出来的（`slide`）等他拖起来才停：出字时它几乎一直在走，按一下就停的话点什么都点不着，不知不觉也不再跟着最新。
    private lazy var finger = Finger(on: self)

    /// 接住滑着的画面的那一下只算停住，不算点了底下那一样（按看得见的点，点到的却是排在那里的另一样）；拖照样拖得起来，拖起来就归系统的滚动。没在滑就不碍事。
    private final class Finger: UIGestureRecognizer {
        private weak var lift: ContentLift?
        private var holds = false

        init(on lift: ContentLift) {
            self.lift = lift
            super.init(target: nil, action: nil)
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            if holds { return touches.forEach { ignore($0, for: event) } }
            guard let lift, lift.travels else { return state = .failed }
            holds = true
            state = .began
            lift.grabbed(true)
            lift.halt()
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { state = .ended }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .cancelled }
        override func canPrevent(_ other: UIGestureRecognizer) -> Bool { !(other is UIPanGestureRecognizer) }

        override func reset() {
            guard holds else { return }
            holds = false
            if let lift, !lift.scrolled { lift.grabbed(false) }
        }
    }

    /// 露着的那一片在内容里的位置，连同页头、回复框底下的
    private var shown: CGRect? { scrollView?.bounds }
    private var window: CALayer? { scrollView?.layer }

    /// 内容里的 `y` 停在可见区上沿时的偏移，到头为止
    private func bounded(_ y: CGFloat) -> CGFloat {
        guard let scroll = scrollView else { return 0 }
        let inset = scroll.adjustedContentInset
        return max(-inset.top, min(y - inset.top, scroll.contentSize.height + inset.bottom - scroll.bounds.height))
    }

    private func place(at offset: CGFloat) { scrollView?.contentOffset.y = offset }

    /// 他正滚着：手指拖着、惯性，与点状态栏回顶、旁白翻页。手指只是搁着不算
    var scrolled: Bool { scrollView.map { $0.isDragging || $0.isDecelerating || $0.isScrollAnimating } ?? false }

    /// 手指甩出去的惯性当场停下。Mac 上没有叫停它的口子（惯性在系统自己的线程里走，事件也拦不到），等它走完。
    func stopCoasting() { scrollView?.stopScrollingAndZooming() }

    /// 滚动区的安全区边距变了时（改宽：阅读栏两侧的留白跟着变），UIKit 按边距之差把横向偏移也挪一截；
    /// SwiftUI 只在底边锚定（贴着最新）时把偏移整个重算回来。没贴着最新时这一截留着、每改一次宽再叠一截，对话整段往一侧滑出可见区。挪回来。
    func level(by width: CGFloat) {
        scrollView?.contentOffset.x -= width
    }

    private var scrollView: UIScrollView? {
        var view = probe?.superview
        while let current = view, !(current is UIScrollView) { view = current.superview }
        return view as? UIScrollView
    }

    private var content: UIView? { sequence(first: probe, next: \.?.superview).first { $0?.superview is UIScrollView } ?? nil }
    #else
    private var content: NSView? { probe?.enclosingScrollView?.documentView }

    /// 露着的那一片在内容里的位置，连同页头底下的
    private var shown: CGRect? { probe?.enclosingScrollView?.contentView.bounds }
    private var window: CALayer? { probe?.enclosingScrollView?.contentView.layer }

    /// 内容里的 `y` 停在可见区上沿时的偏移，到头为止
    private func bounded(_ y: CGFloat) -> CGFloat {
        guard let scroll = probe?.enclosingScrollView, let document = scroll.documentView else { return 0 }
        let inset = scroll.contentInsets
        return max(-inset.top, min(y - inset.top, document.frame.height + inset.bottom - scroll.contentView.bounds.height))
    }

    private func place(at offset: CGFloat) {
        guard let scroll = probe?.enclosingScrollView else { return }
        owed = nil
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: offset))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    var scrolled: Bool { probe?.scrolled ?? false }

    func stopCoasting() {}
    #endif

    struct Anchor {
        let lift: ContentLift
    }

    final class Probe: PlatformView {
        #if os(macOS)
        /// 系统在挪头一下之前就报滚起来了，滚完（连惯性）再报一次；滚动视图没有属性可读
        fileprivate private(set) var scrolled = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            scrolled = false
            guard let scroll = enclosingScrollView else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(began), name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            NotificationCenter.default.addObserver(self, selector: #selector(ended), name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        }

        @objc private func began() { scrolled = true }
        @objc private func ended() { scrolled = false }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        #endif
    }
}

#if os(iOS)
typealias PlatformView = UIView
typealias PlatformWindow = UIWindow
extension ContentLift.Anchor: UIViewRepresentable {
    func makeUIView(context: Context) -> ContentLift.Probe {
        let probe = ContentLift.Probe()
        probe.isUserInteractionEnabled = false
        lift.probe = probe
        return probe
    }

    func updateUIView(_ probe: ContentLift.Probe, context: Context) {}
}
#else
typealias PlatformView = NSView
typealias PlatformWindow = NSWindow
extension ContentLift.Anchor: NSViewRepresentable {
    func makeNSView(context: Context) -> ContentLift.Probe {
        let probe = ContentLift.Probe()
        lift.probe = probe
        return probe
    }

    func updateNSView(_ probe: ContentLift.Probe, context: Context) {}
}
#endif
