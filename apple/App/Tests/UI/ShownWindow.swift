import SwiftUI
import Testing
import Vision

#if os(iOS)
import UIKit
#else
import AppKit
#endif

struct ShownWindow {
    #if os(iOS)
    private let window: UIWindow

    init(_ root: some View) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
    }

    func close() { window.isHidden = true }

    private func image() throws -> CGImage {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        return try #require(image.cgImage)
    }
    #else
    private let window: NSWindow
    private let host: NSHostingView<AnyView>

    init(_ root: some View) throws {
        host = NSHostingView(rootView: AnyView(root))
        host.frame = NSRect(x: 0, y: 0, width: 560, height: 260)
        window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
    }

    func close() {
        host.rootView = AnyView(EmptyView())
        window.contentView = nil
        window.close()
    }

    private func image() throws -> CGImage {
        host.layoutSubtreeIfNeeded()
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        return try #require(image.cgImage)
    }
    #endif

    /// 窗口此刻画出来的文字（对截图做文字识别）：用户看到什么就是什么；测试里读屏没开，SwiftUI 不生成读屏元素，只能这样读。
    func text() throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        try VNImageRequestHandler(cgImage: try image()).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}
