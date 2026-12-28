import SwiftUI

/// 垫在对话内容底下的一块：从它找到平台的滚动视图
extension ContentLift {
    struct Anchor {
        let lift: ContentLift
        /// 跟着最新：可见区变矮了仍停在底。只有 Mac 要管（`Probe`），手机上键盘升降系统连位置一起挪
        let sticks: Bool
    }

    final class Probe: PlatformView {
        #if os(macOS)
        /// 系统在挪头一下之前就报滚起来了，滚完（连惯性）再报一次；滚动视图没有属性可读
        private(set) var scrolled = false
        fileprivate weak var lift: ContentLift?
        fileprivate var sticks = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            scrolled = false
            guard let scroll = enclosingScrollView else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(began), name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            NotificationCenter.default.addObserver(self, selector: #selector(ended), name: NSScrollView.didEndLiveScrollNotification, object: scroll)
            scroll.contentView.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: scroll.contentView)
        }

        @objc private func began() { scrolled = true }
        @objc private func ended() { scrolled = false }

        /// 窗口改矮时系统先挪位置、后改可见区的框：挪的那一下按旧的高算越过了底，被裁回来，框变矮之后就差着那一截，最后几行压在回复框下。
        /// 它自己记着的位置已经是对的，读数照那个报、不会再变，所以在框变完的这一刻停到底，不靠读数。
        @objc private func resized() { if sticks { lift?.stand(at: .infinity) } }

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
        probe.lift = lift
        lift.probe = probe
        return probe
    }

    func updateNSView(_ probe: ContentLift.Probe, context: Context) { probe.sticks = sticks }
}
#endif
