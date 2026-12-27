import CueEditor
import SwiftUI

/// 全 App 的系统输入框都经这里。占位字用第三档墨色：系统的占位灰在纸与玻璃上不到 4.5:1。
struct Field: View {
    private let prompt: LocalizedStringResource
    private let label: LocalizedStringResource
    private let text: Binding<String>
    private let axis: Axis
    @Environment(\.palette) private var palette

    /// `label` 是读屏念的名字，占位字说不清这是哪一栏时才另给。
    init(_ prompt: LocalizedStringResource, text: Binding<String>, label: LocalizedStringResource? = nil, axis: Axis = .horizontal) {
        self.prompt = prompt
        self.label = label ?? prompt
        self.text = text
        self.axis = axis
    }

    var body: some View {
        TextField(text: text, prompt: Text(verbatim: String(localized: prompt)).foregroundStyle(palette.ink3), axis: axis) { Text(verbatim: String(localized: label)) }.textTint()
    }
}

extension View {
    /// 文字的选区与光标用系统此刻的强调色（用户没另选时就是 AccentColor 色集），同 AppKit 的文字框。
    /// SwiftUI 按环境里的 tint 画它们，根上那个是墨色（`withPalette`）：选中的字是灰的，看着像没拿到键盘。
    func textTint() -> some View { tint(.accentColor) }
}

extension View {
    /// 看上去是一个输入框的整块都点得进：里面的文字区只有字那么高，挂在画出外形的那一处（底、玻璃、一行的框），四周留的空与图标旁的空处都算它的。
    /// 点落在空处时光标到离得最近的字、按住拖着选字，指针同在字上；前面的按钮照常先接；只是摆着看的图标与字要自己放过点按（`allowsHitTesting(false)`），Mac 上它们会把这一下吃掉。
    /// `takesFiles`：拖文件到空处同拖到字上（只 Mac）。
    func fieldArea(enabled: Bool = true, takesFiles: Bool = false) -> some View {
        background {
            if enabled {
                FieldArea(takesFiles: takesFiles).readerHidden(true)
            }
        }
    }

    #if os(iOS)
    /// 系统表单里独占一行的输入框：表单给行留的边距点不中，由这里自己留、算进输入框。
    func fieldRow() -> some View {
        padding(.horizontal, Spacing.block).padding(.vertical, Spacing.group).frame(minHeight: 52)
            .fieldArea()
            .listRowInsets(EdgeInsets())
    }
    #endif
}

#if os(macOS)
private struct FieldArea: NSViewRepresentable {
    let takesFiles: Bool

    func makeNSView(context: Context) -> Area { Area() }

    /// 只有收附件的才登记：藏着的视图登记了照样抢拖放，收着的搜索面板正叠在新会话的输入框上。
    func updateNSView(_ area: Area, context: Context) {
        if takesFiles { area.registerForDraggedTypes(NSPasteboard.fileTypes) } else { area.unregisterDraggedTypes() }
    }

    /// 不把点按直接交给文字区：落在它框上面、下面的点，AppKit 不看横向的位置，一律当成最前、最后。
    final class Area: NSView {
        /// 这一次按下定住的光标；没定住（组着字、停用）就没有，接着拖也不选字。
        private var anchor: Int?

        /// 透明的视图系统当成标题栏的底：输入框在窗口顶上那一排时（活预览的地址），按住空处会拖着窗口走。
        override var mouseDownCanMoveWindow: Bool { false }

        private var pointing = false

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }

        /// 指针照这一点点下去归谁：归空处或文字是工字，移到前面的按钮上换回箭头。
        /// 不用 `pointerStyle`：它按整块的框算，不看前面盖着什么，按钮上也是工字（真指针实测）。
        override func mouseMoved(with event: NSEvent) {
            let hit = window?.contentView?.superview?.hitTest(event.locationInWindow), writes = hit === self || hit is NSText
            if writes { NSCursor.iBeam.set() } else if pointing { NSCursor.arrow.set() }
            pointing = writes
        }

        override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

        override func mouseExited(with event: NSEvent) {
            if pointing { NSCursor.arrow.set() }
            pointing = false
        }

        /// 拖来的文件：文字区接不接、怎么收，都问它自己。
        private var receiver: NSTextView? { inputAbove as? NSTextView }

        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { receiver?.draggingEntered(sender) ?? [] }
        override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { receiver?.draggingUpdated(sender) ?? [] }
        override func draggingExited(_ sender: (any NSDraggingInfo)?) { receiver?.draggingExited(sender) }
        override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { receiver?.prepareForDragOperation(sender) ?? false }
        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { receiver?.performDragOperation(sender) ?? false }
        override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) { receiver?.concludeDragOperation(sender) }

        override func mouseDown(with event: NSEvent) {
            anchor = nil
            guard let input = inputAbove else { return }
            if input.editor == nil || window?.firstResponder !== input.editor { window?.makeFirstResponder(input) }
            // 拼音还没上屏时点哪里都接着组字，同点在字上
            guard let editor = input.editor, editor.isEditable, !editor.hasMarkedText() else { return }
            let index = editor.nearestIndex(to: event)
            anchor = index
            editor.setSelectedRange(NSRange(location: index, length: 0))
        }

        override func mouseDragged(with event: NSEvent) {
            guard let anchor, let editor = inputAbove?.editor else { return }
            let index = editor.nearestIndex(to: event)
            editor.setSelectedRange(NSRange(location: min(anchor, index), length: abs(index - anchor)))
        }
    }
}

private extension NSView {
    var isInput: Bool { self is NSTextField || self is NSTextView }
    var editor: NSTextView? { self as? NSTextView ?? (self as? NSTextField)?.currentEditor() as? NSTextView }
}

private extension NSTextView {
    func nearestIndex(to event: NSEvent) -> Int {
        let point = convert(event.locationInWindow, from: nil), shown = visibleRect.intersection(bounds).insetBy(dx: 1, dy: 1)
        return characterIndexForInsertion(at: NSPoint(x: min(max(point.x, shown.minX), shown.maxX), y: min(max(point.y, shown.minY), shown.maxY)))
    }
}
#else
private struct FieldArea: UIViewRepresentable {
    let takesFiles: Bool

    func makeUIView(context: Context) -> Area { Area() }
    func updateUIView(_ area: Area, context: Context) {}

    final class Area: UIView {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { super.hitTest(point, with: event) == nil ? nil : inputAbove }
    }
}

private extension UIView {
    var isInput: Bool { self is UITextField || self is UITextView }
}
#endif

private extension PlatformView {
    /// 底紧挨着画在内容后面：照画的先后，自己之后的头一个输入框就是它垫着的那个。不按位置找：收着的搜索面板一直留在窗口里，会和别的输入框叠在同一处。
    var inputAbove: PlatformView? {
        sequence(first: self, next: \.superview).lazy.compactMap { view in
            view.superview?.subviews.drop { $0 !== view }.dropFirst().lazy.compactMap(\.input).first
        }.first
    }

    var input: PlatformView? { isInput ? self : subviews.lazy.compactMap(\.input).first }
}
