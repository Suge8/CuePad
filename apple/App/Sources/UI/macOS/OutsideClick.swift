#if os(macOS)
import AppKit
import SwiftUI

extension View {
    /// 这一块里的输入框拿着键盘（`focused`）时，点在这一块外面就交出键盘。AppKit 点在不接焦点的地方（页面空白、卡片、纸面）不换第一响应者，输入框一直拿着键盘，"失焦就收起、记下"永远等不来。
    /// 只看按下、不吞事件：点到的东西照常响应，点到别的输入框照常接过键盘。
    func resignsFocusOnOutsideClick(_ focused: Bool) -> some View { background { OutsideClick(focused: focused) } }
}

private struct OutsideClick: NSViewRepresentable {
    let focused: Bool

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ probe: Probe, context: Context) { probe.focused = focused }

    final class Probe: NSView {
        var focused = false
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                MainActor.assumeIsolated { self?.pressed(event) }
                return event
            }
        }

        isolated deinit { monitor.map(NSEvent.removeMonitor) }

        private func pressed(_ event: NSEvent) {
            guard focused, let window, event.window === window, !convert(bounds, to: nil).contains(event.locationInWindow) else { return }
            window.makeFirstResponder(nil)
        }
    }
}
#endif
