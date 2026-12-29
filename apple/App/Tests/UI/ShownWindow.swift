#if os(iOS)
import CueTestSupport
import SwiftUI
import Testing
import UIKit

/// 摆上屏的一扇窗，按界面元素读：屏上写着什么、有哪些钮。
struct ShownWindow {
    let window: UIWindow
    private static var shown = 0

    init(_ root: some View) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        if Self.shown == 0 { try Self.makeElements(true) }
        Self.shown += 1
        window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
    }

    func close() {
        window.isHidden = true
        Self.shown -= 1
        if Self.shown == 0 { try? Self.makeElements(false) }
    }
}

extension ShownWindow {
    /// 屏上写着这句，停住了：写着它的那一块收尾在窗口里（长的一段开头常在屏外；以这句开头的，开头在窗口里也算），过一会儿还在原处；正滚着、正滑进来的不算。
    func shows(_ words: String) async -> Bool {
        guard let seen = place(of: words) else { return false }
        await quietPeriod(.milliseconds(50))
        return place(of: words) == seen
    }

    private func place(of words: String) -> CGRect? {
        // 换行不拆词的写法在字之间夹了看不见的连接符（`Text(wholeWords:)`）
        let screen = window.bounds.minY...window.bounds.maxY
        return Self.elements(in: window).lazy.compactMap { element -> CGRect? in
            guard let label = element.accessibilityLabel?.replacing("\u{2060}", with: ""), label.contains(words) else { return nil }
            let frame = element.accessibilityFrame
            return screen.contains(frame.maxY) || label.hasPrefix(words) && screen.contains(frame.minY) ? frame : nil
        }.first
    }

    /// 屏上叫这个名字的钮。
    func button(_ label: String) -> NSObject? {
        Self.elements(in: window).first { $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button) }
    }

    /// 屏上的文字输入框。
    func field() -> UITextView? { Self.field(in: window) }

    private static func field(in view: UIView) -> UITextView? {
        (view as? UITextView).flatMap { $0.isEditable ? $0 : nil } ?? view.subviews.lazy.compactMap(field).first
    }

    /// 眼前那一页滚到底。
    func scrollToBottom() throws {
        var view = window.hitTest(CGPoint(x: window.bounds.midX, y: window.bounds.midY), with: nil)
        while let current = view, !(current is UIScrollView) { view = current.superview }
        let scroll = try #require(view as? UIScrollView)
        scroll.layoutIfNeeded()
        scroll.contentOffset.y = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
    }

    /// SwiftUI 只在有辅助技术时才生成元素：和 XCTest 一样打开"自动化"无障碍。整个进程一份，开着几扇窗都靠它，最后一扇关了才还原。
    private static func makeElements(_ on: Bool) throws {
        let library = try #require(dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW))
        let set = try #require(dlsym(library, "_AXSSetAutomationEnabled"))
        unsafeBitCast(set, to: (@convention(c) (Int32) -> Void).self)(on ? 1 : 0)
    }

    private static func elements(in node: NSObject) -> [NSObject] {
        if node.isAccessibilityElement { return [node] }
        if let elements = node.accessibilityElements as? [NSObject] { return elements.flatMap { Self.elements(in: $0) } }
        guard let view = node as? UIView else { return [] }
        return view.subviews.filter { !$0.isHidden && $0.alpha > 0 }.flatMap { Self.elements(in: $0) }
    }
}
#endif
