#if os(iOS)
import SwiftUI
import UIKit.UIGestureRecognizerSubclass

extension View {
    func watchesTouches(_ pressed: @escaping (CGPoint) -> Void) -> some View {
        background { TouchWatch { point, _ in pressed(point) } }
    }
}

/// 手指每次落下说一声：落在窗口的哪一点、在不在自己这块里面。只看，不拦：那一下照样归底下的东西。
struct TouchWatch: UIViewRepresentable {
    /// 除了这样的一下：落在自己外面、又在同一个滚动区里。它认下来，点按、长按都不再算，拖动照旧（系统的列表滑开一行后也这样）
    var takesOutside = false
    let down: (CGPoint, _ inside: Bool) -> Void

    func makeUIView(context: Context) -> Probe { Probe(takesOutside: takesOutside) }
    func updateUIView(_ view: Probe, context: Context) { view.down = down }

    final class Probe: UIView {
        fileprivate let takesOutside: Bool
        var down: (CGPoint, _ inside: Bool) -> Void = { _, _ in }
        private lazy var watch = Watch(probe: self)

        init(takesOutside: Bool) {
            self.takesOutside = takesOutside
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { nil }

        override func willMove(toWindow window: UIWindow?) {
            super.willMove(toWindow: window)
            watch.view?.removeGestureRecognizer(watch)
            window?.addGestureRecognizer(watch)
        }

        fileprivate func scrolls(with other: UIView?) -> Bool {
            let scroll = sequence(first: self as UIView, next: \.superview).first { $0 is UIScrollView }
            return scroll.map { other?.isDescendant(of: $0) == true } ?? false
        }
    }

    final class Watch: UIGestureRecognizer, UIGestureRecognizerDelegate {
        private weak var probe: Probe?

        init(probe: Probe) {
            self.probe = probe
            super.init(target: nil, action: nil)
            delegate = self
        }

        /// 系统来问接不接这一下时看一眼；不归它的都不接，底下的手势不知道有它
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let probe else { return false }
            let inside = probe.bounds.contains(touch.location(in: probe))
            probe.down(touch.location(in: nil), inside)
            return probe.takesOutside && !inside && probe.scrolls(with: touch.view)
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { state = .recognized }

        /// 它接下的，别的手势等它先定，它一认下就都作废。不让它们等就拦不住：SwiftUI 的按钮也在手指落下那一刻认下，系统让位置深的先算（iOS 27 实测）
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { !(other is UIPanGestureRecognizer) }
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}
#endif
