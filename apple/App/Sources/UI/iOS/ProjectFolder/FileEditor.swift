#if os(iOS)
import CueText
import SwiftUI
import UIKit

@Observable
final class FileTextHandle {
    @ObservationIgnored fileprivate weak var view: FileTextView?
    fileprivate(set) var focused = false
    /// 往下还有没有没露全的改动
    fileprivate(set) var more = false
    func type(_ text: String) { view?.insertText(text) }
    func undo() { view?.undoManager?.undo() }
    func next() { view?.next() }
}

/// 项目文件夹里的一份字：代码与 Markdown 同一页，点哪儿改哪儿；没有草稿的只能看。
/// 正文只由它写：打字报给草稿，草稿要换版（跟上 Mac、合并）经 `handle` 当场换进来，不等界面刷新——晚一拍，接着打的字就把旧的又写回去了。
struct FileEditor: UIViewRepresentable {
    let name: String
    let draft: FileDraft?
    /// 他从哪一版改起的：和它不一样的就是没发的
    let base: String
    /// Mac 上那一版，和它改了哪几处
    let version: FileVersion
    let start: Int?
    /// 正文铺满整屏，页头与底栏各盖住多少
    let covered: EdgeInsets
    let handle: FileTextHandle
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var size

    func makeUIView(context: Context) -> FileTextView {
        let view = FileTextView(FileLook(name, palette, size))
        view.onFocus = { [handle] in handle.focused = $0 }
        view.onMore = { [handle] in handle.more = $0 }
        view.start = start
        handle.view = view
        return view
    }

    func updateUIView(_ view: FileTextView, context: Context) {
        view.clear(covered)
        view.show(version, draft, base: base, look: FileLook(name, palette, size))
    }
}

final class FileTextView: UITextView, UITextViewDelegate {
    private let storage = NSTextStorage()
    private let layout: FileLayout
    private weak var draft: FileDraft?
    private var base = ""
    private var version = FileVersion()
    /// 照那一版排好的记号：打字时只是挪位置，不重算
    private var arrived = FileMarks()
    /// 文稿里有几道代码围栏
    private var fences = 0
    /// 改过的几处此刻各是哪几行；只删的是空的，在接上来的那一行上
    private var places: [Range<Int>] = []
    private var width: CGFloat = 0
    private var floor: CGFloat = 0
    private var more = false
    var start: Int?
    var onFocus: (Bool) -> Void = { _ in }
    var onMore: (Bool) -> Void = { _ in }

    init(_ look: FileLook) {
        layout = FileLayout(look)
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
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// 开着时草稿也会换：换成另一处的同一份（`Workspace.current`），或者在那一处删掉了、只能看（没有草稿）。停在哪儿照旧。
    func show(_ version: FileVersion, _ draft: FileDraft?, base: String, look: FileLook) {
        let repaints = !look.looks(like: layout.look), arrives = version != self.version, swaps = self.draft !== draft || draft == nil && arrives
        guard repaints || arrives || swaps || base != self.base else { return }
        if repaints || arrives { arrived = FileMarks(version, .sent, look) }
        (self.version, self.base, layout.look, isEditable) = (version, base, look, draft != nil)
        tintColor = UIColor(look.palette.signature)
        if swaps {
            if self.draft?.handle.file === self { self.draft?.handle.file = nil }
            self.draft = draft
            draft?.handle.file = self
        }
        let text = swaps ? draft?.body ?? version.text : self.text ?? ""
        if repaints || text != self.text { load(text) } else { mark() }
    }

    /// 顶上让出页头那么高；停在最顶上的跟着退下来，不留在页头底下。
    func clear(_ covered: EdgeInsets) {
        floor = covered.bottom + Spacing.part
        guard contentInset.top != covered.top else { return }
        let resting = contentOffset.y <= -contentInset.top
        contentInset.top = covered.top
        if resting { contentOffset.y = -covered.top }
    }

    /// 换一版：光标与页面停在原来那一行，上面多几行少几行都不跳。
    func load(_ text: String) {
        let was = self.text ?? "", cursor = selectedRange.location, top = was.isEmpty ? nil : topLine
        storage.setAttributedString(layout.look.painted(text))
        typingAttributes = layout.look.plain
        fences = layout.look.fences(in: text)
        mark()
        guard let top else { return }
        selectedRange = NSRange(location: TextMerge.caret(cursor, from: was, to: text), length: 0)
        stop(at: layout.line(holding: TextMerge.caret(top.at, from: was, to: text)), gap: top.gap)
    }

    /// 点进代码先给英文键盘，不跟着聊天那边的拼音走；要写中文照样切。
    override var textInputMode: UITextInputMode? {
        layout.look.isProse ? super.textInputMode : UITextInputMode.activeInputModes.first { $0.primaryLanguage?.hasPrefix("en") == true } ?? super.textInputMode
    }

    // MARK: 打字

    /// 打字时只换动过的那几行的样子；代码围栏多一道、少一道，底下的都跟着换。
    private func repaint() {
        let at = selectedRange, fences = layout.look.fences(in: storage.string)
        var lines = NSUnionRange(layout.characters(of: layout.line(holding: layout.touched.location)), layout.characters(of: layout.line(holding: NSMaxRange(layout.touched))))
        if fences != self.fences { lines.length = storage.length - lines.location }
        self.fences = fences
        let piece = layout.look.painted(storage.string, only: lines).attributedSubstring(from: lines)
        storage.beginEditing()
        piece.enumerateAttributes(in: NSRange(location: 0, length: piece.length)) { attributes, range, _ in
            storage.setAttributes(attributes, range: NSRange(location: lines.location + range.location, length: range.length))
        }
        storage.endEditing()
        selectedRange = at
        typingAttributes = layout.look.plain
    }

    /// 没上屏的拼音不算改动：不上色、不报给草稿，点了发送也不会写进文件。
    func textViewDidChange(_: UITextView) {
        // 系统只重画字的那一栏，不知道行号与垫的底画到了两边
        setNeedsDisplay()
        guard markedTextRange == nil else { return }
        repaint()
        mark()
        draft?.changed(body: text)
    }

    func textViewDidBeginEditing(_: UITextView) { focus(true) }
    func textViewDidEndEditing(_: UITextView) { focus(false) }

    /// 键盘上面那排键（`CodeKeys`）浮在正文上：打字时底下让出它那么高，正在写的那行不被它挡住。
    private func focus(_ on: Bool) {
        contentInset.bottom = on && !layout.look.isProse ? CodeKeys.clearance : 0
        onFocus(on)
    }

    // MARK: 停在哪儿

    /// 第几行在页里的框
    private func frame(of line: Int) -> CGRect { layout.frame(of: line).offsetBy(dx: textContainerInset.left, dy: textContainerInset.top) }

    /// 一处改动从哪儿到哪儿，连同它上面原来有的
    private func span(of place: Range<Int>) -> (top: CGFloat, bottom: CGFloat) {
        (layout.top(of: place.lowerBound) + textContainerInset.top, place.isEmpty ? frame(of: place.lowerBound).minY : frame(of: place.upperBound - 1).maxY)
    }

    /// 页头底下露出来的第一行从第几个字起，离页顶多远
    private var topLine: (at: Int, gap: CGFloat) {
        let line = layout.line(at: contentOffset.y + adjustedContentInset.top - textContainerInset.top)
        return (layout.starts[line], frame(of: line).minY - contentOffset.y)
    }

    private func stop(at line: Int, gap: CGFloat) { contentOffset.y = max(-adjustedContentInset.top, frame(of: line).minY - gap) }

    override func layoutSubviews() {
        super.layoutSubviews()
        if width != bounds.width {
            width = bounds.width
            let sides = layout.look.sides(in: width)
            textContainerInset = UIEdgeInsets(top: Spacing.item, left: sides.left, bottom: Spacing.vacant * 3, right: sides.right)
        }
        if let start, bounds.height > 0 {
            self.start = nil
            reveal(start - 1)
        }
        if more != (places.last.flatMap(offset) != nil) {
            more.toggle()
            // 正在排版：晚一步再告诉界面
            Task { onMore(more) }
        }
    }

    /// 打开时停在那一行；不用滚就看得见的，停在最顶上。搜到的亮一下，改过的本来就垫着底。
    private func reveal(_ line: Int) {
        guard layout.starts.indices.contains(line) else { return }
        let place = places.first { $0.lowerBound == line }
        contentOffset.y = resting(at: span(of: place ?? line..<line + 1))
        if contentOffset.y < 0 { contentOffset.y = -adjustedContentInset.top }
        guard place == nil else { return }
        let row = frame(of: line), band = UIView(frame: CGRect(x: row.minX, y: row.minY, width: textContainer.size.width, height: row.height).insetBy(dx: -Spacing.item, dy: 0))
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

    /// 要看的那一处停在哪儿：离屏顶三成，正在视线上；长的往上靠，尽量整处露出来。
    private func resting(at span: (top: CGFloat, bottom: CGFloat)) -> CGFloat {
        let gap = max(contentInset.top + Spacing.section, min(bounds.height * 0.3, bounds.height - floor - (span.bottom - span.top)))
        return max(-adjustedContentInset.top, min(span.top - gap, end))
    }

    /// 滑到底是滑到哪儿
    private var end: CGFloat { contentSize.height + adjustedContentInset.bottom - bounds.height }

    // MARK: 改过的

    /// 记号照 Mac 上那一版记，落在他此刻的正文里：那几行挪到了第几行，他自己添的、改的是没发的。
    private func mark() {
        guard markedTextRange == nil else { return }
        let now = text ?? "", mine = base == now ? nil : TextMerge.kept(base, in: now)
        let kept = version.text == now ? nil : version.text == base ? mine : TextMerge.kept(version.text, in: now)
        var marks = arrived
        if let kept {
            // 原来有的钉在接上来的那一行上：在它上面打字，它不动；那一行也改写了，就算同一位置上的那一行
            func place(_ line: Int) -> Int {
                if let now = kept[line] { return now }
                let above = kept[..<line].lastIndex { $0 != nil }, below = kept[line...].lazy.compactMap(\.self).first ?? layout.starts.count - 1
                return min((above.flatMap { kept[$0] } ?? -1) + line - (above ?? -1), below)
            }
            marks.lines = Dictionary(marks.lines.compactMap { line, mark in kept[line].map { ($0, mark) } }) { $1 }
            marks.above = Dictionary(marks.above.sorted { $0.key < $1.key }.map { (place($0.key), $0.value) }, uniquingKeysWith: +)
        }
        if let mine { for line in Set(layout.starts.indices).subtracting(mine.compactMap(\.self)) { marks.lines[line] = .unsent } }
        let sent = IndexSet(marks.lines.filter { $0.value == .sent }.keys).rangeView
        places = (sent + marks.above.keys.filter { line in !sent.contains { $0.lowerBound == line } }.map { $0..<$0 }).sorted { $0.lowerBound < $1.lowerBound }
        layout.show(marks)
        setNeedsDisplay()
        setNeedsLayout()
    }

    /// 这一处还没露全的话，接着滑到哪儿：没走到的停过去；已经在里头、一屏放不下的，翻一屏，上一屏的末两行还留着。
    private func offset(for place: Range<Int>) -> CGFloat? {
        let span = span(of: place), shown = bounds.height - floor, rest = resting(at: span)
        guard span.bottom > contentOffset.y + shown else { return nil }
        let next = rest > contentOffset.y + 1 ? rest : min(contentOffset.y + shown - contentInset.top - Spacing.vacant, end)
        return next > contentOffset.y + 1 ? next : nil
    }

    /// 同一屏里都看见了的，一次过去
    fileprivate func next() {
        guard let next = places.lazy.compactMap(offset).first else { return }
        setContentOffset(CGPoint(x: 0, y: next), animated: true)
    }
}

/// 键盘上面那一排：手机键盘上难打的几个。
struct CodeKeys: View {
    let handle: FileTextHandle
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
