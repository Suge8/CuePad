#if os(macOS)
import AppKit
import SwiftUI
@testable import CuePad

/// Mac 上摆着的一扇窗，按界面元素读；触控板上的直接交给对话的滚动视图
struct ShownWindow {
    private let window = TestWindow(size: CGSize(width: 1280, height: 860))

    static func chat(_ services: AppServices) throws -> Self {
        let workspace = Workspace(services: services)
        workspace.setLayout(.wide)
        services.follow { await workspace.follow() }
        services.follow { await services.viewer.follow(workspace) }
        return Self(MainRoot(workspace: workspace).environment(services))
    }

    private init(_ root: some View) {
        window.contentView = NSHostingView(rootView: root)
        window.orderBack(nil)
        // 有辅助功能的客户端来问过，界面才生成元素。问自己不要授权
        var windows: CFTypeRef?
        AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as CFString, &windows)
    }

    /// 关上的窗口 AppKit 还攥着（此刻的事件记着它落在哪扇窗），先把界面卸下来，不然连着会话库都放不掉
    func close() {
        window.contentView = nil
        window.close()
    }

    var bounds: CGRect { CGRect(origin: .zero, size: window.frame.size) }

    /// SwiftUI 的元素没有声明那份协议，答得上的才答，所以按对象动态地问（`AnyObject`）
    var elements: [Element] {
        func all(_ node: AnyObject) -> [AnyObject] { [node] + ((node.accessibilityChildren?() ?? nil) ?? []).flatMap { all($0 as AnyObject) } }
        return window.contentView.map(all)?.map { node in
            // 钮的名字在标签里，正文在值里
            let label = node.accessibilityLabel?() ?? "", words = label.isEmpty ? (node.accessibilityValue as (() -> Any?)?)?() as? String ?? "" : label
            return Element(
                node: node, words: words, hint: node.accessibilityHelp?() ?? nil, isButton: node.accessibilityRole?() == .button,
                frame: fromTop(window.convertFromScreen(node.accessibilityFrame?() ?? .zero)))
        } ?? []
    }

    private func fromTop(_ frame: CGRect) -> CGRect { CGRect(x: frame.minX, y: bounds.height - frame.maxY, width: frame.width, height: frame.height) }

    private func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    /// 页头底下露着的从哪起
    var openTop: CGFloat? { chat.map { fromTop($0.convert($0.bounds, to: nil)).minY + $0.contentInsets.top } }

    /// 回复框的上沿
    var replyTop: CGFloat? { elements.first { ($0.node as? NSTextView)?.isEditable == true }?.frame.minY }

    private var chat: NSScrollView? {
        window.contentView.map(views)?.compactMap { $0 as? NSScrollView }.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
    }

    var motion: Motion? {
        guard let chat, let content = chat.documentView, let layer = content.layer, let shown = layer.presentation(), let root = window.contentView?.layer, let screen = root.presentation() else { return nil }
        let lag = shown.convert(CGPoint.zero, to: screen).y - layer.convert(CGPoint.zero, to: root).y
        return Motion(top: chat.contentView.bounds.minY, height: content.frame.height, lag: root.contentsAreFlipped() ? lag : -lag)
    }

    /// 写着 `words` 的那一块此刻画在窗口的哪，连同还没走完的滑动。正文各是一块视图，量它画着的那一层：元素报的框先变，过几十毫秒才交到屏上
    func drawn(_ words: String) -> CGRect? {
        let text = window.contentView.map(views)?.first { ($0.accessibilityValue() as? String)?.contains(words) == true }
        guard let text = text?.layer?.presentation(), let screen = window.contentView?.layer?.presentation() else { return elements.first { $0.words.contains(words) }?.frame }
        let frame = text.convert(text.bounds, to: screen)
        return screen.contentsAreFlipped() ? frame : fromTop(frame)
    }

    /// 末尾干着活的那只画在窗口的哪。它自己一层（`Unlifted`），单独走
    var figure: CGRect? {
        let figure = window.contentView.map(views)?.last { String(reflecting: type(of: $0)).contains("Unlifted") }
        guard let figure = figure?.layer?.presentation(), let screen = window.contentView?.layer?.presentation() else { return nil }
        let frame = figure.convert(figure.bounds, to: screen)
        return screen.contentsAreFlipped() ? frame : fromTop(frame)
    }

    /// 每把一帧交出去之后叫一次。Core Animation 在一圈快歇下时交（次序 2_000_000），排在它后面
    func afterEachCommit(_ read: @escaping () -> Void) -> Watch {
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 2_000_001) { _, _ in MainActor.assumeIsolated { read() } }!
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        return Watch(observer: observer)
    }

    struct Watch {
        fileprivate let observer: CFRunLoopObserver
        func stop() { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
    }

    // MARK: 触控板

    func tap(_ element: Element) async { _ = element.node.accessibilityPerformPress?() }

    /// 搭一下手，难免带动一两点
    func touch() async {
        for phase in [1, 2, 2, 2] as [Int64] {
            await NextFrame.wait()
            scroll(phase, by: phase == 1 ? 1 : 0)
        }
        scroll(4, by: 0)
    }

    /// 划过去，到头就松手，滚动视图照离手时的快慢接着滑；给了 `held` 就停在那里做完它再松手，没有惯性
    func swipe(_ distance: CGFloat, over time: Duration, held: (() async throws -> Void)? = nil) async rethrows {
        defer { scroll(4, by: 0) }
        let began = ContinuousClock.now
        var gone: CGFloat = 0
        repeat {
            await NextFrame.wait()
            let to = (distance * min(1, (ContinuousClock.now - began) / time)).rounded()
            // 触控板上搭上手的那一下就带着位移
            if to != gone { scroll(gone == 0 ? 1 : 2, by: to - gone) }
            gone = to
        } while gone != distance.rounded()
        guard held != nil else { return }
        try await held?()
        // 停住的手指也在微微地动。一点不动的滚动视图不收，松手时还照停住之前的快慢算惯性
        for step in 0..<8 {
            await NextFrame.wait()
            scroll(2, by: step.isMultiple(of: 2) == (distance > 0) ? 1 : -1)
        }
    }

    /// `phase`：搭上手 1、挪 2、离手 4
    private func scroll(_ phase: Int64, by distance: CGFloat) {
        DebugScene.scroll(0, 0, in: window, phase: phase, dx: 0, dy: distance, detached: true).map { chat?.scrollWheel(with: $0) }
    }
}
#endif
