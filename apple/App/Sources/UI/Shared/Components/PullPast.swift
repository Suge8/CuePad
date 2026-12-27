import SwiftUI

/// 滚到头，外面还有另一面。两条路去：点钮一步到，拉着走到哪露到哪。
struct Beyond {
    let go: () -> Void
    let pulled: (PullPast.Stroke) -> Void
}

/// 滚到头还往外拉，外面是另一面（Cue 页的两面，`CueWatch.pull`）。这里只报拉出了多远，走到哪、落在哪一面归接的人。
/// 挂在滚动区的内容里（`.background`）：到没到头问那块系统的滚动区。
///
/// 在头上停过一会儿再起手才拉得动（`Rest`）：从中间一把滑到头、连着甩几下到头的，收不住的后半截是滚动区自己的回弹。
///
/// 手机上滚动区到头照样跟着手指让出一截，这里只读手指又走了多远。Mac 的滚动区给不出跟手的一截：鼠标滚轮没有手指按着这回事，到头就不动；
/// 触控板的回弹又硬，手走了一大截画面才让出一点。所以到头之后往外的那几下由这里接过来，不再给它；往回拉到原处，剩下的还归它，接着滚。
struct PullPast {
    /// 走过全程的几成，1 就到了另一面；speed 是每秒几成
    enum Stroke {
        case moved(CGFloat)
        case released(CGFloat, speed: CGFloat)
    }

    let edge: VerticalEdge
    let pulled: (Stroke) -> Void

    /// 从一面到另一面，手指走这么远。
    fileprivate static let reach: CGFloat = 260

    /// 在头上停没停过。两次之间没歇够的算同一把：甩到头之后多甩的几下、滚轮到头之后还在来的那些，都跟着这一把的第一下。
    fileprivate struct Rest {
        private static let enough: TimeInterval = 0.4
        private var short: TimeInterval = 0
        private var last: TimeInterval = 0
        private(set) var pulls = false

        /// 差一点没到头不算没到：拉一截放回，手指很难正好回到原处。
        mutating func at(_ now: TimeInterval, room: CGFloat) { if room > ChatFollow.slack { short = now } }
        /// 起手：手指落下，滚轮的每一格
        mutating func began(_ now: TimeInterval) { pulls = now - short >= Self.enough && (pulls || now - last >= Self.enough) }
        mutating func acted(_ now: TimeInterval) { last = now }
    }
}

#if os(iOS)
extension PullPast: UIViewRepresentable {
    func makeUIView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.isUserInteractionEnabled = false
        return anchor
    }

    func updateUIView(_ anchor: Anchor, context: Context) { anchor.pull = self }

    final class Anchor: UIView {
        fileprivate var pull: PullPast?
        private weak var scroll: UIScrollView?
        private var moving: NSKeyValueObservation?
        private var rest = Rest()
        /// 到头那一刻手指走到哪；没在拉是 nil
        private var start: CGFloat?
        private var travel: CGFloat = 0

        override func didMoveToWindow() {
            super.didMoveToWindow()
            scroll?.panGestureRecognizer.removeTarget(self, action: nil)
            scroll = window == nil ? nil : sequence(first: superview, next: { $0?.superview }).lazy.compactMap { $0 as? UIScrollView }.first
            scroll?.panGestureRecognizer.addTarget(self, action: #selector(panned))
            moving = scroll?.observe(\.contentOffset) { [weak self] _, _ in MainActor.assumeIsolated { self?.moved() } }
            if scroll == nil { release(at: travel) }
        }

        private func moved() { if let past { rest.at(CACurrentMediaTime(), room: -past) } }

        @objc private func panned(_ pan: UIPanGestureRecognizer) {
            guard let pull else { return }
            defer { rest.acted(CACurrentMediaTime()) }
            let outward: CGFloat = pull.edge == .top ? 1 : -1, finger = pan.translation(in: nil).y * outward
            switch pan.state {
            case .began, .changed:
                if pan.state == .began { rest.began(CACurrentMediaTime()) }
                // 起头才问到没到头：拉着时对话又长出一条，这一头挪远了，手还在往外拉
                if start == nil, rest.pulls, let past, past > 0 { start = finger }
                guard let start, finger >= start else { return release(at: 0) }
                travel = max(0, finger - start)
                pull.pulled(.moved(travel / PullPast.reach))
            case .ended: release(at: travel, speed: pan.velocity(in: nil).y * outward)
            default: release(at: travel)
            }
        }

        private func release(at end: CGFloat, speed: CGFloat = 0) {
            guard start != nil else { return }
            (start, travel) = (nil, 0)
            pull?.pulled(.released(end / PullPast.reach, speed: speed / PullPast.reach))
        }

        /// 越过这一头多少；还没到头是负的
        private var past: CGFloat? {
            guard let scroll, let pull else { return nil }
            let inset = scroll.adjustedContentInset, top = -inset.top
            return pull.edge == .top ? top - scroll.contentOffset.y : scroll.contentOffset.y - max(top, scroll.contentSize.height + inset.bottom - scroll.bounds.height)
        }
    }
}
#else
extension PullPast: NSViewRepresentable {
    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ anchor: Anchor, context: Context) { anchor.pull = self }

    final class Anchor: NSView {
        fileprivate var pull: PullPast?
        private var monitor: Any?
        /// 这一次滑动（滚轮是这一格）落在这块滚动区上
        private var owns = false
        private var rest = Rest()
        /// 拉着松的手：剩下的惯性不给新露出来的那面，它会平白滚走一截
        private var landed = false
        private var drift = CGSize.zero
        /// 到头之后往外走了多远
        private var travel: CGFloat = 0
        private var speed: CGFloat = 0
        private var last: TimeInterval = 0
        private var settling: Task<Void, Never>?

        /// 滚轮一格走全程的几成：一格露个头，两格就过去。隔这么久没有下一格才算停下，一格一格慢慢滚的也接得上。
        private static let notch: CGFloat = 0.28
        private static let pause: TimeInterval = 0.7

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            monitor.map(NSEvent.removeMonitor)
            monitor = nil
            guard window != nil else { return release(at: travel) }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self else { return event }
                return take(event) ? nil : event
            }
        }

        /// 返回真：这一下是在拉，不再给滚动区。
        private func take(_ event: NSEvent) -> Bool {
            guard let scroll = enclosingScrollView, let pull, event.window === window else { return false }
            let wheel = event.phase.isEmpty && event.momentumPhase.isEmpty, lands = !event.phase.isDisjoint(with: [.began, .mayBegin])
            let room = room(in: scroll, to: pull.edge)
            rest.at(event.timestamp, room: room)
            defer {
                last = event.timestamp
                if event.momentumPhase.isEmpty { rest.acted(event.timestamp) }
            }
            if lands { release(at: travel) }
            if lands || (wheel && travel == 0) {
                rest.began(event.timestamp)
                (landed, drift) = (false, .zero)
            }
            if lands || wheel {
                let hit = window?.contentView?.hitTest(event.locationInWindow), under = (hit as? ColumnHostingView)?.scroll(under: event) ?? hit
                owns = under?.isDescendant(of: scroll) == true
            }
            // 手指落下那一下总放行：接走了，另一面的这一层看不到，会拿着上一次的归属接着算
            guard owns, rest.pulls, !lands else { return false }
            guard event.momentumPhase.isEmpty else { return landed }
            guard event.phase.isDisjoint(with: [.ended, .cancelled]) else {
                guard travel > 0 else { return false }
                landed = true
                release(at: travel, speed: event.phase == .ended && event.timestamp - last < 0.1 ? speed : 0)
                // 换过去之后指针底下是另一面了：这一次滑动由起头的这块收尾，不然它停在半路上等松手
                scroll.scrollWheel(with: event)
                return true
            }
            let out = pull.edge == .top ? event.scrollingDeltaY : -event.scrollingDeltaY
            drift.width += abs(event.scrollingDeltaX)
            drift.height += abs(out)
            if travel == 0 { guard room < 0.5, out > 0, drift.height > drift.width else { return false } }

            let stepped = wheel && !event.hasPreciseScrollingDeltas, step = stepped ? (out > 0 ? 1 : -1) * Self.notch * PullPast.reach : out
            if event.timestamp > last { speed = speed * 0.6 + step / (event.timestamp - last) * 0.4 }
            guard travel + step > 0 else {
                if travel > 0 { release(at: 0) }
                return stepped
            }
            travel += step
            if stepped {
                withAnimation(Motion.nudge ?? Motion.fade) { pull.pulled(.moved(travel / PullPast.reach)) }
                if travel > PullPast.reach / 2 { release(at: travel) }
            } else {
                pull.pulled(.moved(travel / PullPast.reach))
            }
            if wheel, travel > 0 { settle() }
            return true
        }

        /// 滚轮没有松手：停下不滚就算。
        private func settle() {
            settling?.cancel()
            settling = Task { [weak self] in
                guard (try? await Task.sleep(for: .seconds(Self.pause))) != nil, let self else { return }
                release(at: travel)
            }
        }

        private func release(at end: CGFloat, speed: CGFloat = 0) {
            settling?.cancel()
            guard travel > 0 else { return }
            (travel, self.speed) = (0, 0)
            pull?.pulled(.released(end / PullPast.reach, speed: speed / PullPast.reach))
        }

        /// 往这一头还滚得动多少；弹过了头是负的
        private func room(in scroll: NSScrollView, to edge: VerticalEdge) -> CGFloat {
            let clip = scroll.contentView, way: CGFloat = edge == .top ? -1 : 1
            return (clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: way * 1e6)).minY - clip.bounds.minY) * way
        }
    }
}
#endif
