import SwiftUI

/// 垫在对话内容底下的一块：从它找到平台的滚动视图
extension ContentLift {
    struct Anchor {
        let lift: ContentLift
    }

    final class Probe: PlatformView {
        #if os(macOS)
        /// 系统在挪头一下之前就报滚起来了，滚完（连惯性）再报一次；滚动视图没有属性可读
        private(set) var scrolled = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            scrolled = false
            guard let scroll = enclosingScrollView else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(began), name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            NotificationCenter.default.addObserver(self, selector: #selector(ended), name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        }

        @objc private func began() { scrolled = true }
        @objc private func ended() { scrolled = false }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        #endif
    }
}

#if os(iOS)
typealias PlatformView = UIView
typealias PlatformWindow = UIWindow
extension ContentLift.Anchor: UIViewRepresentable {
    func makeUIView(context: Context) -> ContentLift.Probe {
        let probe = ContentLift.Probe()
        probe.isUserInteractionEnabled = false
        lift.probe = probe
        return probe
    }

    func updateUIView(_ probe: ContentLift.Probe, context: Context) {}
}
#else
typealias PlatformView = NSView
typealias PlatformWindow = NSWindow
extension ContentLift.Anchor: NSViewRepresentable {
    func makeNSView(context: Context) -> ContentLift.Probe {
        let probe = ContentLift.Probe()
        lift.probe = probe
        return probe
    }

    func updateNSView(_ probe: ContentLift.Probe, context: Context) {}
}
#endif
