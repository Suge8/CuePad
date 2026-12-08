#if os(iOS)
import SwiftUI
import UIKit

/// 侧栏拉出来了几成（0 收着，1 全开）：手指拖着时跟着手指，松手与点钮时用弹簧走完。
/// 侧栏连同它底下那片天色（`SidebarVeil`）是一整张，从屏幕左边外面平移进来：全开要走这一整张的宽（`travel`），手指拖多少它走多少。
@Observable
final class NarrowSlide {
    var progress: CGFloat = 0

    /// 侧栏那一列最多占屏宽的几成；它底下那片天色的软边照着它摆（`SidebarVeil` 的 `edge`）。
    nonisolated static let column: CGFloat = 0.70

    /// 那一整张（侧栏那一列加天色的软边）占屏宽的几成：天色到这里淡完，再往右那一页不蒙天色地透上来。
    /// 探出屏外的那版（1.1）右边三成几乎全蒙着，被否（`App/AGENTS.md`）。
    nonisolated static let sheet: CGFloat = 0.94

    /// 侧栏那一列多宽：只占左边一列，右边空着（点它收回），大屏上不无限变宽。
    nonisolated static func reach(in width: CGFloat) -> CGFloat { min(width * column, 320) }

    /// 从收着到全开那一整张走多远：它自己的宽，收着时整张在屏幕左边外面。
    nonisolated static func travel(in width: CGFloat) -> CGFloat { width * sheet }

    /// 拉出这么几成时，那一整张离停稳的位置还差多远（往左是负）。
    nonisolated static func shift(_ progress: CGFloat, in width: CGFloat) -> CGFloat { (progress - 1) * travel(in: width) }

    func set(open: Bool, velocity: CGFloat = 0, reduceMotion: Bool) {
        let target: CGFloat = open ? 1 : 0
        let distance = target - progress
        guard distance != 0 else { return }
        let speed = velocity / distance
        // 走的是大半屏宽：远距离的那根弹簧（`travel`），短的那根前一百毫秒就走完大半，看着是一跳
        withAnimation(Motion.spatial(Motion.travel(velocity: speed), reduceMotion: reduceMotion)) { progress = target }
    }
}

struct NarrowPan: UIGestureRecognizerRepresentable {
    let slide: NarrowSlide
    let workspace: Workspace
    let reduceMotion: Bool

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Arbiter { Arbiter(workspace: workspace) }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        guard let view = pan.view else { return }
        let width = NarrowSlide.travel(in: view.bounds.width)
        switch pan.state {
        case .began:
            context.coordinator.start = slide.progress
            view.window?.endEditing(true)
        case .changed:
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                slide.progress = min(max(context.coordinator.start + pan.translation(in: view).x / width, 0), 1)
            }
        case .ended, .cancelled:
            let speed = pan.velocity(in: view).x / width
            let open = pan.state == .cancelled ? workspace.sidebarOpen : slide.progress + speed * Self.projection > 0.5
            workspace.sidebarOpen = open
            slide.set(open: open, velocity: speed, reduceMotion: reduceMotion)
        default: break
        }
    }

    private static let projection: CGFloat = 0.2

    final class Arbiter: NSObject, UIGestureRecognizerDelegate {
        let workspace: Workspace
        var start: CGFloat = 0
        private static let edge: CGFloat = 20

        init(workspace: Workspace) { self.workspace = workspace }

        /// 手指落下那一刻问工作区（不靠界面刷新时抄一份）：推进去的页上右滑是系统的返回，侧栏只在每格的根页上拉。
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            let open = workspace.sidebarOpen
            guard workspace.layout == .narrow, open || workspace.path.isEmpty else { return false }
            guard let pan = recognizer as? UIPanGestureRecognizer, let root = pan.view else { return false }
            let velocity = pan.velocity(in: root)
            guard abs(velocity.x) > abs(velocity.y), open ? velocity.x < 0 : velocity.x > 0 else { return false }
            let point = pan.location(in: root)
            // 底栏上横着拖是拖它那块玻璃
            if !open, point.y > root.bounds.maxY - root.safeAreaInsets.bottom - NarrowTabBar.clearance { return false }
            let start = point.x - pan.translation(in: root).x
            let edge = start < Self.edge || start > root.bounds.width - Self.edge
            var hit = root.hitTest(point, with: nil)
            while let view = hit, view !== root {
                if view.isFirstResponder, view is UITextInput { return false }
                if !edge, let scroll = view as? UIScrollView, scroll.isScrollEnabled, scroll.contentSize.width > scroll.bounds.width + 1 {
                    let inset = scroll.adjustedContentInset
                    let room = velocity.x > 0
                        ? scroll.contentOffset.x > -inset.left + 1
                        : scroll.contentOffset.x < scroll.contentSize.width - scroll.bounds.width + inset.right - 1
                    if room { return false }
                }
                hit = view.superview
            }
            return true
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard let root = recognizer.view, let scroll = other.view as? UIScrollView, other === scroll.panGestureRecognizer else { return false }
            return scroll.isDescendant(of: root)
        }
    }
}

struct NarrowKeyboard: UIViewRepresentable {
    let sidebarOpen: Bool

    func makeUIView(context: Context) -> UIView { UIView() }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func updateUIView(_ view: UIView, context: Context) {
        if sidebarOpen, !context.coordinator.wasOpen { view.window?.endEditing(true) }
        context.coordinator.wasOpen = sidebarOpen
    }

    final class Coordinator { var wasOpen = false }
}
#endif
