#if os(iOS)
import SwiftUI
import UIKit

struct HorizontalPan: UIGestureRecognizerRepresentable {
    let allows: (CGFloat) -> Bool
    let changed: (CGFloat) -> Void
    let ended: (_ commits: Bool, _ velocity: CGFloat) -> Void
    /// 手指在这一块里的哪（横着）
    var located: (CGFloat) -> Void = { _ in }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) { context.coordinator.allows = allows }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        switch pan.state {
        case .began, .changed:
            changed(pan.translation(in: pan.view).x)
            located(context.converter.localLocation.x)
        case .ended:
            // 松手那一下也可能带着一段位移（快滑时最后一次移动与松手同一帧）
            changed(pan.translation(in: pan.view).x)
            ended(true, pan.velocity(in: pan.view).x)
        case .cancelled, .failed: ended(false, 0)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private static let edge: CGFloat = 28
        var allows: (CGFloat) -> Bool = { _ in true }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            let x = pan.location(in: nil).x, width = pan.view?.window?.bounds.width ?? .infinity
            return abs(velocity.x) > abs(velocity.y) * 1.5 && x > Self.edge && x < width - Self.edge && allows(velocity.x)
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard other is UIPanGestureRecognizer, let view = recognizer.view, let outer = other.view, outer !== view, view.isDescendant(of: outer) else { return false }
            return (outer as? UIScrollView)?.panGestureRecognizer !== other
        }
    }
}
#endif
