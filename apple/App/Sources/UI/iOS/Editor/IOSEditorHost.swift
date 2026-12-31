#if os(iOS)
import CueEditor
import CueText
import SwiftUI
import UIKit

@Observable
final class IOSEditorHandle {
    @ObservationIgnored fileprivate weak var view: CueTextView?
    /// 正文由项目文件那一页写时是它（`FileEditor`）
    @ObservationIgnored weak var file: FileTextView?
    let spot = AttachmentSpot()
    @ObservationIgnored fileprivate var refocus = false
    fileprivate var focusChanges = 0
    var source: ComposerSource?

    var text: String? { view?.storedText }
    var composing: Bool { (file ?? view)?.markedTextRange != nil }
    func insert(_ files: [IncomingFile]) { view?.insert(files) }
    var focused: Bool {
        _ = focusChanges
        return view?.isFirstResponder == true
    }
    func focus() { view?.becomeFirstResponder() }
    func replace(_ text: String) {
        if let file { return file.load(text) }
        guard let view else { return }
        let before: String = view.text, location = view.selectedRange.location
        view.storedText = text
        view.selectedRange = NSRange(location: TextMerge.caret(location, from: before, to: view.text), length: 0)
        view.invalidateIntrinsicContentSize()
    }
}

extension IOSEditorHandle {
    /// 正文此刻露出的那一块，原样画成一张图，连同它在窗口里的框：盖层收起时纸带着它飞回卡上（`CardFlight`）。
    func face() -> (face: FlightFace, page: CGRect)? {
        guard let view, let window = view.window else { return nil }
        let image = UIGraphicsImageRenderer(bounds: view.bounds, format: Self.format(window)).image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: false)
        }
        guard let cgImage = image.cgImage else { return nil }
        let inset = view.textContainerInset, offset = view.contentOffset
        let text = CGPoint(x: inset.left - offset.x, y: inset.top - offset.y)
        return (FlightFace(image: cgImage, scale: image.scale, text: text), view.convert(view.bounds, to: nil))
    }

    /// 编辑器挂在 `frame`（它在窗口里的框）上之后的第一帧，在屏外照 `IOSEditorHost` 的设置另建一个文本视图画出来：盖层从卡飞来时纸上换成它，
    /// 落地时与真的那个逐像素一样，原位换上（`CardFlight`）。字从哪起不用等画就知道（`text`），画（`draw`）可以晚一帧。
    /// 外观与字号档跟着窗口（主题按字号档放大，`CueEditorTheme.scaled`）；框顶上压着安全区时系统把真的那个的正文往下让出那截，屏外这个照着让。
    static func firstScreen(_ text: String, theme: CueEditorTheme, files: any CueFileStore, frame: CGRect, in window: UIWindow)
        -> (text: CGPoint, draw: () -> FlightFace?)
    {
        let traits = window.traitCollection, scaled = theme.scaled(for: traits)
        let top = max(0, window.safeAreaInsets.top - frame.minY)
        let side = scaled.horizontalInset(forWidth: frame.width)
        let origin = CGPoint(x: side, y: scaled.verticalInset + top)
        return (origin, {
            let copy = CueTextView(files: files, theme: theme)
            copy.traitOverrides.userInterfaceStyle = traits.userInterfaceStyle
            copy.traitOverrides.preferredContentSizeCategory = traits.preferredContentSizeCategory
            copy.frame = CGRect(origin: .zero, size: frame.size)
            copy.storedText = text
            // 不在窗口里的文本视图也按屏幕的安全区自动让出顶上那截（实测让了 32 点），这里关掉、照真的那个自己让
            copy.contentInsetAdjustmentBehavior = .never
            copy.contentInset.top = top
            copy.contentOffset.y = -top
            copy.layoutIfNeeded()
            // 不用 drawHierarchy(afterScreenUpdates: true)：它要等一次上屏，主线程卡一百多毫秒，起飞那一趟跟着晚出去（实测）
            let image = UIGraphicsImageRenderer(bounds: copy.bounds, format: format(window)).image { context in
                copy.layer.render(in: context.cgContext)
            }
            return image.cgImage.map { FlightFace(image: $0, scale: image.scale, text: origin) }
        })
    }

    private static func format(_ window: UIWindow) -> UIGraphicsImageRendererFormat {
        let format = UIGraphicsImageRendererFormat(for: window.traitCollection)
        format.opaque = false
        return format
    }
}

struct IOSEditorHost: UIViewRepresentable {
    /// 建文本视图那一刻才取：同一份编辑重新上屏（收起再展开）时要写着现在的字，不是刚打开那会儿的。
    let initialText: () -> String
    let theme: CueEditorTheme
    let handle: IOSEditorHandle
    let onChange: (String) -> Void
    var selectionActions: [CueSelectionAction] = []
    var onError: (any Error) -> Void = { _ in }
    var fits = false
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = 0
    var editable = true
    @Environment(AppServices.self) private var services
    @Environment(Workspace.self) private var workspace
    @Environment(\.openPreview) private var openPreview

    final class Coordinator {
        var watching: Task<Void, Never>?
        var focus: [any NSObjectProtocol] = []
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    private static let settle: Duration = .milliseconds(650)

    func makeUIView(context: Context) -> CueTextView {
        let view = CueTextView(files: services.store.files, theme: theme)
        let initialText = initialText()
        view.storedText = initialText
        context.coordinator.watching = AttachmentLooks.follow(services, in: view)
        context.coordinator.focus = [UITextView.textDidBeginEditingNotification, UITextView.textDidEndEditingNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: view, queue: .main) { [handle] _ in
                MainActor.assumeIsolated { handle.focusChanges += 1 }
            }
        }
        view.accessibilityLabel = String(localized: "正文")
        view.accessibilityIdentifier = "card-body"
        // 同 `RouteView` 的柔边：那里的 `scrollEdgeEffectStyle` 传不进 UIKit 的滚动视图，默认是带分隔线的实底，滚进页头时一刀切开
        view.topEdgeEffect.style = .soft
        if fits {
            view.isScrollEnabled = false
            view.alwaysBounceVertical = false
        }
        handle.view = view
        if initialText.isEmpty {
            DispatchQueue.main.async {
                // 推入的转场快停稳了再接键盘：半路接（约 0.45 秒处）转场最后一截被截断，快铺满的页一帧跳到位；等它报完成又要 1.2 秒，键盘来得太晚（都是录屏逐帧量的）
                let controller = sequence(first: view as UIResponder, next: \.next).lazy.compactMap { $0 as? UIViewController }.first
                guard controller?.transitionCoordinator != nil else { return _ = view.becomeFirstResponder() }
                Task {
                    guard (try? await Task.sleep(for: Self.settle)) != nil else { return }
                    view.becomeFirstResponder()
                }
            }
        }
        if let range = DebugHooks.selection {
            DebugHooks.later(.milliseconds(500)) {
                view.becomeFirstResponder()
                view.selectedRange = range
            }
        }
        return view
    }

    func updateUIView(_ view: CueTextView, context: Context) {
        // 光标跟随避开的是滚动 inset；只给正文末尾留白，UIKit 输入时仍会把光标推到纸边。
        if view.contentInset.bottom != bottomInset { view.contentInset.bottom = bottomInset }
        if view.contentInset.top != topInset {
            let atTop = view.contentOffset.y <= -view.adjustedContentInset.top
            view.contentInset.top = topInset
            if atTop { view.contentOffset.y = -view.adjustedContentInset.top }
        }
        view.onChange = onChange
        view.selectionActions = selectionActions
        view.onError = onError
        view.onOpenAttachment = { [weak view, handle, workspace, openPreview] key, name, picture in
            guard let view else { return }
            let frame = picture.offsetBy(dx: -view.contentOffset.x, dy: -view.contentOffset.y)
            handle.spot.open(DraftFile(key: key, name: name), at: frame, in: workspace, with: openPreview)
        }
        if view.isEditable != editable { setEditable(view) }
        if view.theme != theme {
            view.theme = theme
        }
    }

    private func setEditable(_ view: CueTextView) {
        if !editable {
            handle.refocus = view.isFirstResponder
            view.resignFirstResponder()
        }
        view.isEditable = editable
        view.isSelectable = editable
        view.isAccessibilityElement = editable
        view.isUserInteractionEnabled = editable
        if editable, handle.refocus { view.becomeFirstResponder() }
    }

    static func dismantleUIView(_ view: CueTextView, coordinator: Coordinator) {
        coordinator.watching?.cancel()
        coordinator.focus.forEach(NotificationCenter.default.removeObserver)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: CueTextView, context: Context) -> CGSize? {
        guard fits, let width = proposal.width else { return nil }
        return CGSize(width: width, height: uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    }
}
#endif
