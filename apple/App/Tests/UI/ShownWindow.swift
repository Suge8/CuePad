#if os(iOS)
import SwiftUI
import Testing
import UIKit
import Vision

struct ShownWindow {
    let window: UIWindow

    init(_ root: some View) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
    }

    func close() { window.isHidden = true }

    /// 窗口此刻画出来的文字（对截图做文字识别）：用户看到什么就是什么；测试里读屏没开，SwiftUI 不生成读屏元素，只能这样读。
    func text() throws -> String {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        try VNImageRequestHandler(cgImage: try #require(image.cgImage)).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}

extension ShownWindow {
    /// 屏上叫这个名字的钮（要先 `readsElements`）。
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

    /// SwiftUI 只在有辅助技术时才生成元素：和 XCTest 一样打开"自动化"无障碍。
    static func readsElements(_ on: Bool) throws {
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
