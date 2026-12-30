#if os(iOS)
import CueStore
import CueText
import SwiftUI
import UIKit

@Observable
final class CodeHandle {
    @ObservationIgnored fileprivate weak var view: CodeTextView?
    fileprivate(set) var focused = false
    func type(_ text: String) { view?.insertText(text) }
    func undo() { view?.undoManager?.undo() }
    func next() { view?.next() }
}

/// 一份代码：行号、上色、折行，点哪儿改哪儿。
/// 正文只由它写：打字报给草稿，草稿要换版（跟上 Mac、合并）经 `handle` 当场换进来，不等界面刷新——晚一拍，接着打的字就把旧的又写回去了。
struct CodeEditor: UIViewRepresentable {
    let name: String
    let draft: FileDraft
    /// Mac 上的那一版
    let sent: String
    let changed: [ClosedRange<Int>]
    let start: Int?
    /// 正文铺到屏幕顶，页头那一截自己让出来
    let top: CGFloat
    let handle: CodeHandle
    @Environment(\.palette) private var palette

    func makeUIView(context: Context) -> CodeTextView {
        let view = CodeTextView(draft.body, look: CodeLook(name, palette))
        view.onFocus = { [handle] in handle.focused = $0 }
        view.start = start
        handle.view = view
        return view
    }

    func updateUIView(_ view: CodeTextView, context: Context) {
        // 开着时可能换成另一处的同一份（`Workspace.current`）：停在哪儿照旧
        if draft.handle.code !== view {
            draft.handle.code = view
            view.onChange = { [draft] in draft.changed(body: $0) }
            if view.text != draft.body { view.load(draft.body) }
        }
        view.clear(top)
        view.show(sent: sent, changed: changed, palette: palette)
    }
}

/// 用 TextKit 1：它从头往下按顺序排实，第几行在哪儿是准的。TextKit 2 没显示的行高一直是估的，换一版正文、跳到第几行之后页会自己再挪（实测差几十行）。
final class CodeTextView: UITextView, UITextViewDelegate {
    private let storage = NSTextStorage()
    private let layout = NSLayoutManager()
    private let gutter = Gutter()
    private var look: CodeLook
    private var sent = ""
    /// 每行从第几个 UTF-16 字符起
    private var starts = [0]
    /// 都从 0 数：Mac 上那一版里刚改过的几行；它们在此刻的正文里是第几行；改了没发的
    private var arrived = IndexSet(), changed = IndexSet(), unsent = IndexSet()
    private var washes: [UIView] = []
    private var width: CGFloat = 0
    /// 停在第几处改过的；从头看起的还没停在哪一处
    private var place: Int?
    /// 打开时、跳到下一处时，那一行停在屏上面几成处
    private static let eye: CGFloat = 0.3
    var start: Int?
    var onChange: (String) -> Void = { _ in }
    var onFocus: (Bool) -> Void = { _ in }

    init(_ text: String, look: CodeLook) {
        self.look = look
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        super.init(frame: .zero, textContainer: container)
        layout.allowsNonContiguousLayout = false  // UITextView 建起来时会把它打开
        delegate = self
        backgroundColor = .clear
        autocorrectionType = .no
        autocapitalizationType = .none
        smartDashesType = .no
        smartQuotesType = .no
        spellCheckingType = .no
        inlinePredictionType = .no
        contentInsetAdjustmentBehavior = .never
        keyboardDismissMode = .interactive
        alwaysBounceVertical = true
        isFindInteractionEnabled = true
        topEdgeEffect.isHidden = true
        bottomEdgeEffect.isHidden = true
        textContainerInset = UIEdgeInsets(top: Spacing.item, left: CodeLook.gutter, bottom: Spacing.vacant * 3, right: CodeLook.margin)
        gutter.owner = self
        addSubview(gutter)
        load(text)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(sent: String, changed: [ClosedRange<Int>], palette: Palette) {
        let repaints = palette.dark != look.palette.dark || palette.highContrast != look.palette.highContrast
        look.palette = palette
        self.sent = sent
        arrived = IndexSet(changed.flatMap { ($0.lowerBound - 1)..<$0.upperBound })
        tintColor = UIColor(palette.signature)
        if repaints { load(text) }
        mark()
    }

    /// 顶上让出页头那么高；停在最顶上的跟着退下来，不留在页头底下。
    func clear(_ top: CGFloat) {
        guard contentInset.top != top else { return }
        let resting = contentOffset.y <= -contentInset.top
        contentInset.top = top
        if resting { contentOffset.y = -top }
    }

    /// 换一版：光标与页面停在原来那一行，上面多几行少几行都不跳。
    func load(_ text: String) {
        let was = self.text ?? "", cursor = selectedRange.location, top = was.isEmpty ? nil : topLine
        storage.setAttributedString(look.painted(text))
        typingAttributes = look.plain
        starts = Self.starts(text)
        guard let top else { return }
        selectedRange = NSRange(location: TextMerge.caret(cursor, from: was, to: text), length: 0)
        stop(at: line(at: TextMerge.caret(starts(of: top.line, in: was), from: was, to: text)), gap: top.gap)
        mark()
    }

    private func starts(of line: Int, in text: String) -> Int { Self.starts(text)[line] }

    /// 点进代码先给英文键盘，不跟着聊天那边的拼音走；要写中文照样切。
    override var textInputMode: UITextInputMode? {
        UITextInputMode.activeInputModes.first { $0.primaryLanguage?.hasPrefix("en") == true } ?? super.textInputMode
    }

    // MARK: 打字

    /// 打字时只换正在改的那一行的颜色。
    private func repaint() {
        let at = selectedRange, line = (storage.string as NSString).lineRange(for: NSRange(location: at.location, length: 0))
        let piece = look.painted(storage.string, only: line).attributedSubstring(from: line)
        storage.beginEditing()
        piece.enumerateAttributes(in: NSRange(location: 0, length: piece.length)) { attributes, range, _ in
            storage.setAttributes(attributes, range: NSRange(location: line.location + range.location, length: range.length))
        }
        storage.endEditing()
        selectedRange = at
        typingAttributes = look.plain
    }

    /// 没上屏的拼音不算改动：不上色、不报给草稿，点了发送也不会写进文件。
    func textViewDidChange(_: UITextView) {
        starts = Self.starts(text)
        guard markedTextRange == nil else { return gutter.setNeedsDisplay() }
        repaint()
        mark()
        onChange(text)
    }

    func textViewDidBeginEditing(_: UITextView) { focus(true) }
    func textViewDidEndEditing(_: UITextView) { focus(false) }

    /// 键盘上面那排键（`CodeKeys`）浮在正文上：打字时底下让出它那么高，正在写的那行不被它挡住。
    private func focus(_ on: Bool) {
        contentInset.bottom = on ? CodeKeys.clearance : 0
        onFocus(on)
    }

    // MARK: 第几行在哪儿

    private static func starts(_ text: String) -> [Int] {
        var starts = [0]
        for (index, unit) in text.utf16.enumerated() where unit == 10 { starts.append(index + 1) }
        return starts
    }

    private func line(at offset: Int) -> Int {
        var low = 0, high = starts.count
        while high - low > 1 { let middle = (low + high) / 2; if starts[middle] <= offset { low = middle } else { high = middle } }
        return low
    }

    /// 第几行（从 0 数）在页里的框，折行的是整段的。
    private func frame(of line: Int) -> CGRect {
        let next = line + 1 < starts.count ? starts[line + 1] : storage.length, range = NSRange(location: starts[line], length: next - starts[line])
        let frame = range.length == 0 ? layout.extraLineFragmentRect : layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: textContainer)
        return frame.offsetBy(dx: textContainerInset.left, dy: textContainerInset.top)
    }

    private func firstLine(from y: CGFloat) -> Int {
        guard storage.length > 0 else { return 0 }
        return line(at: layout.characterIndexForGlyph(at: layout.glyphIndex(for: CGPoint(x: 0, y: max(0, y - textContainerInset.top)), in: textContainer)))
    }

    /// 页头底下露出来的第一行，离页顶多远
    private var topLine: (line: Int, gap: CGFloat) {
        let line = firstLine(from: contentOffset.y + adjustedContentInset.top)
        return (line, frame(of: line).minY - contentOffset.y)
    }

    @discardableResult
    private func stop(at line: Int, gap: CGFloat) -> CGRect {
        let frame = frame(of: line)
        contentOffset.y = max(-adjustedContentInset.top, frame.minY - gap)
        return frame
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        gutter.frame = CGRect(x: 0, y: contentOffset.y, width: CodeLook.gutter, height: bounds.height)
        gutter.setNeedsDisplay()
        if width != bounds.width {
            width = bounds.width
            lay()
        }
        if let start, bounds.height > 0 {
            self.start = nil
            reveal(start)
        }
    }

    /// 打开时停在那一行；不用滚就看得见的，停在最顶上。搜到的亮一下，改过的本来就垫着底。
    private func reveal(_ line: Int) {
        guard starts.indices.contains(line - 1) else { return }
        let frame = stop(at: line - 1, gap: bounds.height * Self.eye)
        if contentOffset.y < 0 { contentOffset.y = -adjustedContentInset.top }
        place = changed.rangeView.firstIndex { $0.contains(line - 1) }
        guard place == nil else { return }
        let band = UIView(frame: CodeLook.ground(frame, in: bounds.width))
        band.backgroundColor = UIColor(Palette.searchMatch)
        band.isUserInteractionEnabled = false
        insertSubview(band, at: 0)
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            Motion.Fade.animate { band.alpha = 0 }
            try? await Task.sleep(for: .seconds(Motion.Fade.duration))
            band.removeFromSuperview()
        }
    }

    // MARK: 改过的

    /// Mac 上刚改过的那几行，在他此刻的正文里挪到了第几行；他自己添的、改的是没发的。
    private func mark() {
        if text == sent {
            // 新的行号比新的正文先到一步：旧的那版里还没有的行先不标
            (changed, unsent) = (arrived.intersection(IndexSet(starts.indices)), [])
        } else {
            let kept = TextMerge.kept(sent, in: text)
            changed = IndexSet(arrived.compactMap { kept.indices.contains($0) ? kept[$0] : nil })
            unsent = IndexSet(starts.indices).subtracting(IndexSet(kept.compactMap(\.self)))
        }
        lay()
    }

    /// 底是一块块垫在正文下面的，跟着正文滚，滚的时候不重画。
    private func lay() {
        washes.forEach { $0.removeFromSuperview() }
        washes = lay(changed, .sent) + lay(unsent, .unsent)
        gutter.setNeedsDisplay()
    }

    private func lay(_ lines: IndexSet, _ mark: CodeLook.Mark) -> [UIView] {
        let colors = look.colors(mark)
        return lines.rangeView.map { range in
            let wash = UIView(frame: CodeLook.ground(frame(of: range.lowerBound).union(frame(of: range.upperBound - 1)), in: bounds.width))
            let edge = UIView(frame: CGRect(x: 0, y: 0, width: CodeLook.edge, height: wash.frame.height))
            (wash.backgroundColor, edge.backgroundColor, wash.isUserInteractionEnabled) = (colors.ground, colors.edge, false)
            wash.addSubview(edge)
            insertSubview(wash, at: 0)
            return wash
        }
    }

    /// 下一处 Mac 上改过的，到了末一处回到头一处。
    fileprivate func next() {
        let places = Array(changed.rangeView)
        guard !places.isEmpty else { return }
        let next = place.map { ($0 + 1) % places.count } ?? 0
        place = next
        let top = frame(of: places[next].lowerBound).minY - bounds.height * Self.eye
        setContentOffset(CGPoint(x: 0, y: max(-adjustedContentInset.top, min(top, contentSize.height + adjustedContentInset.bottom - bounds.height))), animated: true)
    }

    fileprivate final class Gutter: UIView {
        weak var owner: CodeTextView?

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isUserInteractionEnabled = false
            contentMode = .redraw
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func draw(_: CGRect) {
            guard let owner else { return }
            for line in owner.firstLine(from: owner.contentOffset.y)..<owner.starts.count {
                let top = owner.frame(of: line).minY - owner.contentOffset.y
                guard top < bounds.height else { return }
                owner.look.number(line + 1, marked: owner.changed.contains(line) || owner.unsent.contains(line), at: top)
            }
        }
    }
}

/// 键盘上面那一排：手机键盘上难打的几个。
struct CodeKeys: View {
    let handle: CodeHandle
    @Environment(\.palette) private var palette
    static let clearance = ControlMetrics.height + Spacing.item * 2
    private static let keys = ["{", "}", "(", ")", "\"", ":", "=", "/"]

    var body: some View {
        HStack(spacing: 0) {
            key { handle.type("    ") } label: { Image(.indent) }.accessibilityLabel("缩进")
            ForEach(Self.keys, id: \.self) { mark in key { handle.type(mark) } label: { Text(verbatim: mark).font(Typography.code) } }
            key { handle.undo() } label: { Image(.undo) }.accessibilityLabel("撤销")
        }
        .font(Glyph.control)
        .foregroundStyle(palette.ink)
        .padding(.horizontal, Spacing.item)
        .glass(in: .capsule)
        .padding(.horizontal, Spacing.page).padding(.bottom, Spacing.item)
    }

    private func key(_ action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button(action: action) { label().frame(maxWidth: .infinity, minHeight: ControlMetrics.height).contentShape(.rect) }.buttonStyle(PressStyle())
    }
}
#endif
