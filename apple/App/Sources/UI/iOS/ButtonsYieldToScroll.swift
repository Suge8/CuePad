#if os(iOS)
import SwiftUI
import UIKit.UIGestureRecognizerSubclass

/// 滚动区里的系统按钮（菜单钮都是）把手指让给滚动：从钮上起手也拉得动，拉一截又放回原处不算点了它。系统两样都不管（iOS 27 实测，空白工程里也这样）：
/// - 手指按住过 0.15 秒就交给了钮，滚动区不从系统控件手里要回来，这一下整页拉不动，松手就是点钮。所以先不交，松手才交。
/// - SwiftUI 的滚动区动了以后，菜单钮上等按下的识别器照样等到松手，手指回到钮上菜单就弹出来。所以滚动一开始就让它们作废。
/// 挂在窗口上，哪一页的滚动区、哪颗钮都经过这一处。
struct ButtonsYieldToScroll: UIViewRepresentable {
    func makeUIView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.isUserInteractionEnabled = false
        return anchor
    }

    func updateUIView(_ anchor: Anchor, context: Context) {}

    final class Anchor: UIView {
        private let hold = Hold()

        override func willMove(toWindow window: UIWindow?) {
            super.willMove(toWindow: window)
            hold.view?.removeGestureRecognizer(hold)
            window?.addGestureRecognizer(hold)
        }
    }

    /// 自己从不认出来，只在落下到松手之间留着手指（`delaysTouchesBegan`）；按住出菜单、点按都由钮自己的识别器认，它们照常看得到手指。
    /// 钮没拿到手指就不会变成按下的样子，由这里代它亮：等的时间同滚动区原来交出手指的那一下，一滚就熄。
    final class Hold: UIGestureRecognizer {
        private weak var button: UIButton?
        private var pans: [UIPanGestureRecognizer] = []

        init() {
            super.init(target: nil, action: nil)
            delaysTouchesBegan = true
            // 鼠标拖不动滚动区
            allowedTouchTypes = [UITouch.TouchType.direct, .pencil].map { NSNumber(value: $0.rawValue) }
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            let under = sequence(first: touches.first?.view, next: { $0?.superview }).compactMap(\.self)
            button = under.lazy.compactMap { $0 as? UIButton }.first
            pans = under.compactMap { ($0 as? UIScrollView)?.panGestureRecognizer }
            guard button != nil, !pans.isEmpty else { return state = .failed }
            perform(#selector(light), with: nil, afterDelay: 0.15)
        }

        @objc private func light() {
            if let button { button.isHighlighted = button.isEnabled }
        }

        private func dim() {
            NSObject.cancelPreviousPerformRequests(withTarget: self)
            button?.isHighlighted = false
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            guard pans.contains(where: { [.began, .changed].contains($0.state) }) else { return }
            dim()
            for press in touches.flatMap({ $0.gestureRecognizers ?? [] }) where press.view === button { press.cancel() }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
        override func reset() {
            dim()
            pans = []
        }
        /// 滚动一认出来，系统就让别的手势都作废：要接着看，不能算进去
        override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    }
}

extension UIGestureRecognizer {
    /// 这一下不再认。系统没有"让别的手势失败"的入口，关一下再开是它认的取消；叫它不管这根手指（`ignore`）对 SwiftUI 的菜单钮不起作用（实测）。
    func cancel() { (isEnabled, isEnabled) = (false, true) }
}
#endif
