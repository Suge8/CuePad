#if os(iOS)
import CueEditor
import CueText
import UIKit

/// 此刻的正文里哪几行有记号，都从 0 数。
struct FileMarks {
    var lines: [Int: FileLook.Mark] = [:]
    /// 这一行上面原来有的
    var above: [Int: [GoneLines]] = [:]

    init() {}

    /// 正文就是这一版
    init(_ version: FileVersion, _ mark: FileLook.Mark, _ look: FileLook) {
        let lines = TextMerge.lines(version.text)
        if version.gone { self.lines = Dictionary(uniqueKeysWithValues: lines.indices.map { ($0, .gone) }) }
        for change in version.changes where change.line <= lines.count {
            let from = change.line - 1, now = from..<min(from + change.count, lines.count)
            for line in now { self.lines[line] = mark }
            if !change.before.isEmpty { above[from] = [GoneLines(look.gone(change, now: Array(lines[now])))] }
        }
    }
}

/// 原来有、现在没了的几行，摆在接上来的那一行上面：看得到，不在正文里，改不了也发不出去。
final class GoneLines: NSObject {
    private let storage: NSTextStorage
    private let layout = NSLayoutManager()
    private let column = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))

    init(_ text: NSAttributedString) {
        storage = NSTextStorage(attributedString: text)
        super.init()
        column.lineFragmentPadding = 0
        layout.addTextContainer(column)
        storage.addLayoutManager(layout)
    }

    func height(in width: CGFloat) -> CGFloat {
        if column.size.width != width { column.size.width = width }
        layout.ensureLayout(for: column)
        return layout.usedRect(for: column).height
    }

    /// 几百行的也只画露出来的
    func draw(at origin: CGPoint, showing clip: CGRect) {
        let shown = layout.glyphRange(forBoundingRect: clip.offsetBy(dx: -origin.x, dy: -origin.y), in: column)
        layout.drawBackground(forGlyphRange: shown, at: origin)
        layout.drawGlyphs(forGlyphRange: shown, at: origin)
    }
}

/// 一份文字连同行号、改过的几处怎么排、怎么画。都画在正文那一层里：滚的时候不重画，打字时跟着字走。
/// 哪一行是什么记号、上面原来有什么，记在那一段字的属性上：前面添几行少几行，系统重排时自己带着走，不另存第几行。
/// 用 TextKit 1：它从头往下按顺序排实，第几行在哪儿是准的。TextKit 2 没显示的行高一直是估的，换一版正文、跳到第几行之后页会自己再挪（实测差几十行）。
final class FileLayout: NSLayoutManager, NSLayoutManagerDelegate {
    var look: FileLook
    /// 头一行写作第几行：「刚改过」的纸上只摆中间一截
    var first = 1
    /// 每行从第几个 UTF-16 字符起
    private(set) var starts = [0]
    /// 刚动过的那一截字
    private(set) var touched = NSRange()
    /// 末尾那一行空着时没有字可记，它上面原来有的在这里
    private var tail: [GoneLines] = []

    init(_ look: FileLook) {
        self.look = look
        super.init()
        delegate = self
    }

    @available(*, unavailable) nonisolated override init() { fatalError() }
    @available(*, unavailable) nonisolated required init?(coder: NSCoder) { fatalError() }

    private var column: NSTextContainer { textContainers[0] }

    nonisolated override func processEditing(for storage: NSTextStorage, edited: NSTextStorage.EditActions, range: NSRange, changeInLength: Int, invalidatedRange: NSRange) {
        if edited.contains(.editedCharacters) { onMain { $0.count(touched: range) } }
        super.processEditing(for: storage, edited: edited, range: range, changeInLength: changeInLength, invalidatedRange: invalidatedRange)
    }

    /// TextKit 的回调都在主线程，只是没有标。
    private nonisolated func onMain<Value: Sendable>(_ body: @MainActor (FileLayout) -> Value) -> Value {
        nonisolated(unsafe) let layout = self
        return MainActor.assumeIsolated { body(layout) }
    }

    private func count(touched: NSRange) {
        self.touched = touched
        starts = [0]
        for (index, unit) in (textStorage?.string ?? "").utf16.enumerated() where unit == 10 { starts.append(index + 1) }
    }

    // MARK: 记号

    /// 只动和原来不一样的，没动的不重排。
    func show(_ marks: FileMarks) {
        guard let storage = textStorage else { return }
        storage.beginEditing()
        for line in starts.indices {
            let range = characters(of: line)
            guard range.length > 0 else { continue }
            func set(_ key: NSAttributedString.Key, _ value: NSObject?) {
                guard storage.attribute(key, at: range.location, effectiveRange: nil) as? NSObject != value else { return }
                if let value { storage.addAttribute(key, value: value, range: range) } else { storage.removeAttribute(key, range: range) }
            }
            set(.fileMark, marks.lines[line].map { $0.rawValue as NSNumber })
            set(.goneLines, marks.above[line].map { $0 as NSArray })
        }
        storage.endEditing()
        let end = characters(of: starts.count - 1).length > 0 ? [] : marks.above[starts.count - 1] ?? []
        if tail != end {
            tail = end
            textContainerChangedGeometry(column)
        }
    }

    private func attribute(_ key: NSAttributedString.Key, of line: Int) -> Any? {
        let range = characters(of: line)
        return range.length > 0 ? textStorage?.attribute(key, at: range.location, effectiveRange: nil) : nil
    }

    private func gone(above line: Int) -> [GoneLines] { characters(of: line).length > 0 ? attribute(.goneLines, of: line) as? [GoneLines] ?? [] : tail }

    // MARK: 第几行在哪儿

    func characters(of line: Int) -> NSRange {
        NSRange(location: starts[line], length: (line + 1 < starts.count ? starts[line + 1] : textStorage?.length ?? 0) - starts[line])
    }

    func line(holding character: Int) -> Int {
        var low = 0, high = starts.count
        while high - low > 1 { let middle = (low + high) / 2; if starts[middle] <= character { low = middle } else { high = middle } }
        return low
    }

    func line(at y: CGFloat) -> Int {
        guard let length = textStorage?.length, length > 0 else { return 0 }
        return y >= extraLineFragmentRect.minY && extraLineFragmentTextContainer != nil ? starts.count - 1
            : line(holding: characterIndexForGlyph(at: glyphIndex(for: CGPoint(x: 0, y: max(0, y)), in: column)))
    }

    /// 第几行的框，折行的是整段的，不含上面让出来的。
    func frame(of line: Int) -> CGRect {
        let range = characters(of: line)
        return range.length == 0 ? extraLineFragmentRect : boundingRect(forGlyphRange: glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: column)
    }

    /// 连同它上面原来有的，从哪儿起
    func top(of line: Int) -> CGFloat { frame(of: line).minY - room(above: line) }

    /// 一行上面让出来多高：原来有的那几行，和段前的空
    private func room(above line: Int) -> CGFloat {
        let space = (attribute(.paragraphStyle, of: line) as? NSParagraphStyle)?.paragraphSpacingBefore ?? 0
        return gone(above: line).reduce(space) { $0 + $1.height(in: column.size.width) }
    }

    /// 一行上面要让开的，是把它整个往下挪、空出一截，不是把它撑高：光标、选中的底都照这一行的框画，撑高了就跟着长一截。
    func layoutManager(
        _: NSLayoutManager, shouldSetLineFragmentRect frame: UnsafeMutablePointer<CGRect>, lineFragmentUsedRect used: UnsafeMutablePointer<CGRect>,
        baselineOffset _: UnsafeMutablePointer<CGFloat>, in column: NSTextContainer, forGlyphRange glyphs: NSRange
    ) -> Bool {
        let at = characterIndexForGlyph(at: glyphs.location), line = line(holding: at)
        guard starts[line] == at else { return false }
        let room = room(above: line)
        frame.pointee.origin.y += room
        used.pointee.origin.y += room
        return room > 0
    }

    func layoutManager(_: NSLayoutManager, paragraphSpacingBeforeGlyphAt _: Int, withProposedLineFragmentRect _: CGRect) -> CGFloat { 0 }

    nonisolated override func setExtraLineFragmentRect(_ frame: CGRect, usedRect used: CGRect, textContainer column: NSTextContainer) {
        let room = onMain { layout in layout.tail.reduce(0) { $0 + $1.height(in: layout.column.size.width) } }
        super.setExtraLineFragmentRect(frame.offsetBy(dx: 0, dy: room), usedRect: used.offsetBy(dx: 0, dy: room), textContainer: column)
    }

    /// 头一行上面也可能让出一截：`UITextView` 照这个框摆正文，从头一行算起的话那一截就被它收掉了。
    nonisolated override func usedRect(for column: NSTextContainer) -> CGRect {
        let used = super.usedRect(for: column)
        return CGRect(x: used.minX, y: 0, width: used.width, height: used.maxY)
    }

    // MARK: 画

    /// 系统一片一片地画，这一片里没有字就跳过去：整片落在让出来的那一截里时，算作离它最近的那个字的。
    nonisolated override func glyphRange(forBoundingRect bounds: CGRect, in column: NSTextContainer) -> NSRange {
        let glyphs = super.glyphRange(forBoundingRect: bounds, in: column)
        return glyphs.length > 0 || numberOfGlyphs == 0 ? glyphs : NSRange(location: glyphIndex(for: CGPoint(x: 0, y: bounds.midY), in: column), length: 1)
    }

    nonisolated override func drawBackground(forGlyphRange glyphs: NSRange, at origin: CGPoint) {
        onMain { $0.drawMarks(at: origin) }
        super.drawBackground(forGlyphRange: glyphs, at: origin)
    }

    /// 行内代码的底只有字那么高：照行高铺满，折成两行的连成一整块。
    nonisolated override func fillBackgroundRectArray(_ rects: UnsafePointer<CGRect>, count: Int, forCharacterRange characters: NSRange, color: UIColor) {
        let spare = onMain { $0.look.spare }
        color.setFill()
        for rect in UnsafeBufferPointer(start: rects, count: count) { UIRectFill(rect.insetBy(dx: 0, dy: spare)) }
    }

    /// 照要画的那一块找是哪几行，不照系统给的字：整片落在让出来的那一截里时，给的字不在这一片里。
    private func drawMarks(at origin: CGPoint) {
        guard let clip = UIGraphicsGetCurrentContext()?.boundingBoxOfClipPath else { return }
        var grounds: [(mark: FileLook.Mark?, top: CGFloat, bottom: CGFloat)] = [], texts: [() -> Void] = []
        // 挨着的几行合成一块画：一行一块的话，纸缩小了画，块与块之间露出细缝
        func lay(_ mark: FileLook.Mark?, _ top: CGFloat, _ bottom: CGFloat) {
            if let last = grounds.last, last.mark == mark, last.bottom == top { grounds[grounds.count - 1].bottom = bottom } else { grounds.append((mark, top, bottom)) }
        }
        for line in line(at: clip.minY - origin.y)..<starts.count {
            let text = frame(of: line).offsetBy(dx: origin.x, dy: origin.y), mark = (attribute(.fileMark, of: line) as? Int).flatMap(FileLook.Mark.init)
            var y = top(of: line) + origin.y
            guard y < clip.maxY else { break }
            for lines in gone(above: line) {
                let corner = CGPoint(x: origin.x, y: y)
                y += lines.height(in: column.size.width)
                lay(.gone, corner.y, y)
                texts.append { lines.draw(at: corner, showing: clip) }
            }
            if mark != nil || attribute(.cueCodeBand, of: line) != nil { lay(mark, y, text.maxY) }
            if !look.isProse { texts.append { self.look.number(self.first + line, marked: mark != nil, at: CGPoint(x: origin.x - FileLook.gutter, y: text.minY)) } }
        }
        for (mark, top, bottom) in grounds {
            // 两头各宽出正文一点；代码的一直铺到页边
            let colors = look.colors(mark), left = origin.x - Spacing.item, right = origin.x + column.size.width + (look.isProse ? Spacing.item : Spacing.block)
            colors.ground.setFill()
            UIRectFill(CGRect(x: left, y: top, width: right - left, height: bottom - top))
            guard let edge = colors.edge else { continue }
            edge.setFill()
            UIRectFill(CGRect(x: left, y: top, width: FileLook.edge, height: bottom - top))
        }
        texts.forEach { $0() }
    }
}

extension NSAttributedString.Key {
    fileprivate static let fileMark = NSAttributedString.Key("cue.fileMark"), goneLines = NSAttributedString.Key("cue.goneLines")
}
#endif
