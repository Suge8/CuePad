#if os(macOS)
import AppKit
import CueEditor
import CueText
import SwiftUI

final class EditorHandle {
    fileprivate weak var textView: CueTextView?
    let spot = AttachmentSpot()
    fileprivate var refocus = false

    var text: String? { textView?.storedText }
    var composing: Bool { textView?.hasMarkedText() == true }
    func insert(_ files: [IncomingFile]) { textView?.insert(files) }
    func focus() {
        if let textView { textView.window?.makeFirstResponder(textView) }
    }
    func replace(_ text: String) {
        guard let textView else { return }
        let before = textView.string, location = textView.selectedRange().location
        textView.storedText = text
        textView.setSelectedRange(NSRange(location: TextMerge.caret(location, from: before, to: textView.string), length: 0))
        textView.invalidateIntrinsicContentSize()
    }
}

extension EditorHandle {
    /// 正文此刻露出的那一块，原样画成一张图，连同它在窗口里的框：盖层收起时纸带着它飞回卡上（`CardFlight`）。
    /// 文本视图是 AppKit 自己画的，`cacheDisplay` 画得出来（SwiftUI 画的截出空白）。
    func face() -> (face: FlightFace, page: CGRect)? {
        guard let textView, let window = textView.window else { return nil }
        let visible = textView.visibleRect, inset = textView.textContainerInset
        guard let image = Self.draw(textView, visible) else { return nil }
        let text = CGPoint(x: inset.width - visible.minX, y: inset.height - visible.minY)
        return (FlightFace(image: image, scale: window.backingScaleFactor, text: text), textView.convert(visible, to: nil))
    }

    /// 编辑器挂在 `frame`（滚动区在窗口里的框）上之后的第一帧，在屏外照 `EditorHost` 的设置另建一个文本视图画出来：盖层从卡飞来时纸上换成它，
    /// 落地时与真的那个逐像素一样，原位换上（`CardFlight`）。字从哪起不用等画就知道（`text`），画（`draw`）可以晚一帧。
    /// 滚动区顶上压着窗口的工具栏区时，AppKit 自动把正文往下让出压着的那截（`automaticallyAdjustsContentInsets`）。
    static func firstScreen(_ text: String, theme: CueEditorTheme, files: any CueFileStore, frame: CGRect, in window: NSWindow)
        -> (text: CGPoint, draw: () -> FlightFace?)
    {
        let top = max(0, frame.maxY - window.contentLayoutRect.maxY)
        let origin = CGPoint(x: theme.horizontalInset(forWidth: frame.width), y: theme.verticalInset + top)
        return (origin, {
            let copy = CueTextView(files: files, theme: theme)
            copy.appearance = window.effectiveAppearance
            copy.storedText = text
            copy.frame = NSRect(origin: .zero, size: frame.size)
            return draw(copy, NSRect(x: 0, y: -top, width: frame.width, height: frame.height))
                .map { FlightFace(image: $0, scale: window.backingScaleFactor, text: origin) }
        })
    }

    private static func draw(_ view: NSView, _ rect: NSRect) -> CGImage? {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        view.cacheDisplay(in: rect, to: rep)
        return rep.cgImage
    }
}

struct EditorHost: NSViewRepresentable {
    /// 建文本视图那一刻才取：同一份编辑重新上屏（收起再展开）时要写着现在的字，不是刚打开那会儿的。
    let initialText: () -> String
    let theme: CueEditorTheme
    let handle: EditorHandle
    let onChange: (String) -> Void
    var onSelectionChange: (Bool) -> Void = { _ in }
    var selectionActions: [CueSelectionAction] = []
    var onSubmit: (() -> Void)?
    var onError: (any Error) -> Void = { _ in }
    var editable = true
    var bottomInset: CGFloat = 0
    var topInset: CGFloat = 0
    /// 正文上面跟着一起滚的一块（`CueEditorView.header`）
    var header: AnyView?
    @Environment(AppServices.self) private var services
    @Environment(Workspace.self) private var workspace
    @Environment(\.openPreview) private var openPreview

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var watching: Task<Void, Never>?
    }

    func makeNSView(context: Context) -> CueEditorView {
        let view = CueEditorView(files: services.store.files, theme: theme)
        view.textView.storedText = initialText()
        context.coordinator.watching = AttachmentLooks.follow(services, in: view.textView)
        view.scrollerStyle = .overlay
        if header != nil {
            let host = NSHostingView(rootView: AnyView(EmptyView()))
            host.sizingOptions = []
            host.safeAreaRegions = []
            view.header = host
        }
        handle.textView = view.textView
        if let range = DebugHooks.selection {
            DebugHooks.later {
                view.window?.makeFirstResponder(view.textView)
                view.textView.setSelectedRange(range)
            }
        }
        return view
    }

    func updateNSView(_ view: CueEditorView, context: Context) {
        if view.contentInsets.bottom != bottomInset { view.contentInsets.bottom = bottomInset }
        view.topInset = topInset
        if let header, let host = view.header as? NSHostingView<AnyView> {
            host.rootView = AnyView(
                header.fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak view] in view?.headerHeight = $0 }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .modifier(WideEnvironment(workspace: workspace, values: context.environment)))
        }
        update(view.textView, root: view, workspace: workspace, opener: openPreview)
    }

    static func dismantleNSView(_ view: CueEditorView, coordinator: Coordinator) { coordinator.watching?.cancel() }

    /// 环境里的由真正上屏的那个宿主给（`FittedEditorHost` 里的 `host` 不上屏，读不到环境）。
    fileprivate func update(_ textView: CueTextView, root: NSView, workspace: Workspace, opener: PreviewOpener?) {
        textView.onChange = onChange
        textView.onSelectionChange = onSelectionChange
        textView.selectionActions = selectionActions
        textView.onSubmit = onSubmit
        textView.onError = onError
        textView.onOpenAttachment = { [weak textView, weak root, handle, workspace] key, name, picture in
            guard let textView, let root else { return }
            var frame = root.convert(picture, from: textView)
            if !root.isFlipped { frame.origin.y = root.bounds.height - frame.maxY }
            handle.spot.open(DraftFile(key: key, name: name), at: frame, in: workspace, with: opener)
        }
        if textView.isEditable != editable { setEditable(textView) }
        if textView.theme != theme { textView.theme = theme }
    }

    private func setEditable(_ textView: CueTextView) {
        let window = textView.window
        if !editable {
            handle.refocus = window?.firstResponder === textView
            if handle.refocus { window?.makeFirstResponder(nil) }
        }
        textView.isEditable = editable
        textView.isSelectable = editable
        textView.setAccessibilityElement(editable)
        if editable, handle.refocus { window?.makeFirstResponder(textView) }
    }
}

struct FittedEditorHost: NSViewRepresentable {
    let host: EditorHost
    @Environment(AppServices.self) private var services
    @Environment(Workspace.self) private var workspace
    @Environment(\.openPreview) private var openPreview

    func makeCoordinator() -> EditorHost.Coordinator { EditorHost.Coordinator() }

    func makeNSView(context: Context) -> CueTextView {
        let textView = CueTextView(files: services.store.files, theme: host.theme)
        context.coordinator.watching = AttachmentLooks.follow(services, in: textView)
        textView.storedText = host.initialText()
        // 高只由 `sizeThatFits` 定，文本视图不自己改：光标进了标题后面那一行空行，末尾空行的高跟着输入属性变矮几点，
        // 它自己缩高时底边不动（上层不是翻转坐标），标题就往下跳，打第一个字又跳回去
        textView.isVerticallyResizable = false
        host.handle.textView = textView
        return textView
    }

    func updateNSView(_ textView: CueTextView, context: Context) { host.update(textView, root: textView, workspace: workspace, opener: openPreview) }

    static func dismantleNSView(_ textView: CueTextView, coordinator: EditorHost.Coordinator) { coordinator.watching?.cancel() }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CueTextView, context: Context) -> CGSize? {
        guard let width = proposal.width else { return nil }
        if nsView.frame.width != width { nsView.setFrameSize(NSSize(width: width, height: nsView.frame.height)) }
        return CGSize(width: width, height: nsView.fittingHeight)
    }
}

#endif
