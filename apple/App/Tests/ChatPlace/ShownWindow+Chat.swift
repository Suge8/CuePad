#if os(iOS)
import SwiftUI
import UIKit
@testable import CuePad

/// 看对话那一页、在上面动手指
extension ShownWindow {
    static func chat(_ services: AppServices) throws -> Self {
        try Self(IOSRoot(services: services).environment(AlertCenter()).environment(\.scenePhase, .active))
    }

    var bounds: CGRect { window.bounds }

    var elements: [Element] {
        Self.elements(in: window).map { Element(
            node: $0, words: $0.accessibilityLabel?.replacing("\u{2060}", with: "") ?? "", hint: $0.accessibilityHint,
            isButton: $0.accessibilityTraits.contains(.button), frame: $0.accessibilityFrame) }
    }

    /// 页头底下露着的从哪起
    var openTop: CGFloat? { chat.map { $0.convert($0.bounds, to: nil).minY + $0.adjustedContentInset.top } }

    /// 回复框的上沿
    var replyTop: CGFloat? { field().map { $0.convert($0.bounds, to: nil).minY } }

    private var chat: UIScrollView? {
        var view = window.hitTest(CGPoint(x: bounds.midX, y: bounds.midY), with: nil)
        while let current = view, !(current is UIScrollView) { view = current.superview }
        return view as? UIScrollView
    }

    var motion: Motion? {
        guard let chat, let content = chat.subviews.max(by: { $0.bounds.height < $1.bounds.height })?.layer, let shown = content.presentation(), let screen = window.layer.presentation()
        else { return nil }
        return Motion(top: chat.contentOffset.y, height: chat.contentSize.height, lag: shown.convert(CGPoint.zero, to: screen).y - content.convert(CGPoint.zero, to: window.layer).y)
    }

    /// 写着 `words` 的那一块此刻画在窗口的哪，连同还没走完的滑动
    func drawn(_ words: String) -> CGRect? {
        guard let motion else { return nil }
        return elements.first { $0.words.contains(words) }?.frame.offsetBy(dx: 0, dy: motion.lag)
    }

    /// 末尾干着活的那只画在窗口的哪。它自己一层（`Unlifted`），单独走
    var figure: CGRect? {
        func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
        guard let figure = all(window).last(where: { String(reflecting: type(of: $0)).contains("Unlifted") })?.layer.presentation(), let screen = window.layer.presentation() else { return nil }
        return figure.convert(figure.bounds, to: screen)
    }

    // MARK: 手指

    private var finger: Finger { Finger(window: window) }
    /// 对话中间，手指常落的地方
    private var middle: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY - 60) }

    func tap(_ element: Element) async { await finger.tap(CGPoint(x: element.frame.midX, y: element.frame.midY)) }

    /// 按在对话上，一会儿就松
    func touch() async { await finger.tap(middle, for: .milliseconds(80)) }

    /// 让画面走 `distance`。手指先挪 10 点系统才认它在拖，这一截画面不跟
    func swipe(_ distance: CGFloat, over time: Duration, held: (() async throws -> Void)? = nil) async rethrows {
        let half = (distance + (distance < 0 ? -10 : 10)) / 2
        try await finger.swipe(from: CGPoint(x: middle.x, y: middle.y - half), to: CGPoint(x: middle.x, y: middle.y + half), over: time, held: held)
    }

    /// 每把一帧交出去之后叫一次：排好的与屏上的是同一份。早一步读到的是排好了、还没上屏的
    func afterEachCommit(_ read: @escaping () -> Void) -> Watch {
        let link = UIUpdateLink(view: window)
        link.addAction(to: .afterCATransactionCommit) { _, _ in read() }
        link.isEnabled = true
        return Watch(link: link)
    }

    struct Watch {
        fileprivate let link: UIUpdateLink
        func stop() { link.isEnabled = false }
    }
}
#endif
