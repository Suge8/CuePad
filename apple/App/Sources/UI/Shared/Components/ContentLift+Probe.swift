import SwiftUI

/// 垫在对话内容底下的一块：从它找到平台的滚动视图，那边内容的高变了报给 `ContentLift.keep`，露着的那一片变了报给 `ContentLift.shifted`
extension ContentLift {
    struct Anchor { let lift: ContentLift }

    final class Probe: PlatformView {
        fileprivate weak var lift: ContentLift?

        #if os(macOS)
        /// 系统在挪头一下之前就报滚起来了，滚完（连惯性）再报一次；滚动视图没有属性可读
        private(set) var scrolled = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            scrolled = false
            guard let scroll = enclosingScrollView, let document = scroll.documentView else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(began), name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            NotificationCenter.default.addObserver(self, selector: #selector(ended), name: NSScrollView.didEndLiveScrollNotification, object: scroll)
            for view in [document, scroll.contentView] {
                view.postsFrameChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: view)
            }
            scroll.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(shifted), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
            lift?.keep()
        }

        @objc private func began() { scrolled = true }
        @objc private func ended() {
            scrolled = false
            lift?.catchUp()
        }

        @objc private func resized() { lift?.keep() }
        @objc private func shifted() { lift?.shifted() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        #else
        private var watches: [NSKeyValueObservation] = []

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let scroll = lift?.scrollView else { return watches = [] }
            watches = [
                scroll.observe(\.contentSize) { [weak self] _, _ in MainActor.assumeIsolated { self?.lift?.keep() } },
                scroll.layer.observe(\.bounds) { [weak self] _, _ in MainActor.assumeIsolated { self?.lift?.shifted() } },
            ]
            lift?.keep()
        }
        #endif
    }
}

extension ContentLift.Anchor {
    fileprivate func made() -> ContentLift.Probe {
        let probe = ContentLift.Probe()
        probe.lift = lift
        lift.probe = probe
        return probe
    }
}

#if os(iOS)
typealias PlatformView = UIView
typealias PlatformWindow = UIWindow
extension ContentLift.Anchor: UIViewRepresentable {
    func makeUIView(context: Context) -> ContentLift.Probe {
        let probe = made()
        probe.isUserInteractionEnabled = false
        return probe
    }

    func updateUIView(_ probe: ContentLift.Probe, context: Context) {}
}
#else
typealias PlatformView = NSView
typealias PlatformWindow = NSWindow
extension ContentLift.Anchor: NSViewRepresentable {
    func makeNSView(context: Context) -> ContentLift.Probe { made() }

    func updateNSView(_ probe: ContentLift.Probe, context: Context) {}
}
#endif
