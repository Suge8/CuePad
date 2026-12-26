#if os(iOS) && DEBUG
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// `IOSInteractionBench` 里要真手指的项：进程内没有入口（系统长按菜单）或要量的就是手势本身（滑动开合侧栏、右滑返回）。
/// App 写 `AWAIT 名 x y`（按）或 `AWAIT 名 x y x2 y2 swipe|drag 秒`（从前一点快滑或慢拖到后一点），屏幕坐标、名字里不带空格；`perf.py` 用 axe 在模拟器上真按、真滑，
/// 量从手指按下（`TouchProbe`）起算。每行的 `landed` 是量完时停在哪（`landed(_:)`），核对手势做了该做的事、没误触。
extension IOSInteractionBench {
    enum Finger {
        case press(CGPoint)
        case swipe(from: CGPoint, to: CGPoint, seconds: Double = 0.25)
        case drag(from: CGPoint, to: CGPoint, seconds: Double)
    }

    typealias Step = (_ name: String, _ window: Duration, _ finger: Finger?, _ action: () -> Void) async -> Void

    static let swipeWindow = Duration.milliseconds(1000)

    static func gestures(
        _ workspace: Workspace, session: UUID, wants: (String) -> Bool, step: Step
    ) async {
        guard let bounds = window?.bounds else { return }
        let left = bounds.width / 4, right = bounds.width * 3 / 4, mid = bounds.midY
        func land(_ root: Route) async {
            workspace.select(root)
            await Task.wait(for: .seconds(1))
        }
        for _ in 0..<2 {
            if wants("滑动开侧栏") {
                await land(.cue)
                await step("滑动开侧栏", swipeWindow, .swipe(from: CGPoint(x: left, y: mid), to: CGPoint(x: right, y: mid))) {}
            }
            if wants("滑动收侧栏") {
                await land(.cue)
                workspace.sidebarOpen = true
                await Task.wait(for: .seconds(1))
                await step("滑动收侧栏", swipeWindow, .swipe(from: CGPoint(x: right, y: mid), to: CGPoint(x: left, y: mid))) {}
            }
            guard wants("右滑返回") else { continue }
            await land(.cue)
            workspace.openSession(session)
            await Task.wait(for: .seconds(1.5))
            await step("右滑返回", swipeWindow, .swipe(from: CGPoint(x: 60, y: mid), to: CGPoint(x: right, y: mid))) {}
        }
    }

    static func landed(_ workspace: Workspace) -> String {
        func brief(_ route: Route) -> String {
            switch route {
            case .project: "project"
            case .card: "card"
            case .session: "session"
            default: "\(route)"
            }
        }
        let root = workspace.narrowTab.root
        return ([root] + workspace.path).map(brief).joined(separator: ">") + (workspace.sidebarOpen ? " 侧栏开" : "")
    }

    static func touch(_ write: @escaping (String) -> Void, _ name: String, _ finger: Finger) async {
        func xy(_ point: CGPoint) -> String { "\(Int(point.x)) \(Int(point.y))" }
        let args = switch finger {
        case let .press(point): xy(point)
        case let .swipe(from, to, seconds): "\(xy(from)) \(xy(to)) swipe \(seconds)"
        case let .drag(from, to, seconds): "\(xy(from)) \(xy(to)) drag \(seconds)"
        }
        await withCheckedContinuation { continuation in
            TouchProbe.arm { continuation.resume() }
            write("AWAIT \(name) \(args)")
        }
    }

    private static func menuInteractions(in view: UIView?) -> [UIInteraction] {
        guard let view else { return [] }
        let here = view.interactions.filter { $0 is UIContextMenuInteraction || String(describing: type(of: $0)).contains("ClickPresentation") }
        return here + view.subviews.flatMap { menuInteractions(in: $0) }
    }

    static func dismissMenus() {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        for interaction in windows.flatMap({ menuInteractions(in: $0) }) {
            if let menu = interaction as? UIContextMenuInteraction { menu.dismissMenu() } else {
                let cancel = NSSelectorFromString("cancelInteraction")
                if interaction.responds(to: cancel) { interaction.perform(cancel) }
            }
        }
    }

    static func longPressTarget(in view: UIView?) -> CGPoint? {
        guard let view, !view.isHidden, view.alpha > 0, let window = view.window ?? (view as? UIWindow) else { return nil }
        let menu = view.interactions.contains { String(describing: type(of: $0)).contains("ClickPresentation") }
        let frame = view.convert(view.bounds, to: window)
        if menu, frame.width > 100, frame.height > 40, window.bounds.contains(frame) { return CGPoint(x: frame.midX, y: frame.midY) }
        for sub in view.subviews { if let found = longPressTarget(in: sub) { return found } }
        return nil
    }
}

private final class TouchProbe: UIGestureRecognizer {
    private static var waiting: (() -> Void)?

    static func arm(_ pressed: @escaping () -> Void) {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        for window in windows where !(window.gestureRecognizers ?? []).contains(where: { $0 is TouchProbe }) {
            let probe = TouchProbe(target: nil, action: nil)
            probe.cancelsTouchesInView = false
            probe.delaysTouchesBegan = false
            probe.delaysTouchesEnded = false
            window.addGestureRecognizer(probe)
        }
        waiting = pressed
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        Self.waiting?()
        Self.waiting = nil
        state = .failed
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}
#endif
