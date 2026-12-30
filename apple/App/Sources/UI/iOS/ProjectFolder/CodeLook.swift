#if os(iOS)
import SwiftUI
import UIKit

/// 一份代码画成什么样：字体、上色、折行的缩进、行号、改过的那几行垫的底。代码页（`CodeTextView`）与「刚改过」那几张纸同一份，纸上看到的就是点开以后的样子。
struct CodeLook {
    /// 改过的行：Mac 上刚改过的是绿的，他改了没发的是蓝的；发到了，蓝的就变绿。
    enum Mark { case sent, unsent }

    /// 行号那一栏多宽，正文从它右边起
    static let gutter: CGFloat = 40, margin = Spacing.block

    var palette: Palette
    private let ink: CodeInk?

    init(_ path: String, _ palette: Palette) { (ink, self.palette) = (CodeInk(path), palette) }

    static func isProse(_ path: String) -> Bool { ["md", "markdown"].contains((path as NSString).pathExtension.lowercased()) }

    /// 行高比字高多出来的，上下各分一半：系统全给在字的上面，垫了底就看得出字偏下
    private static var lift: CGFloat { (Typography.sourceLineHeight - Typography.sourceFont.lineHeight) / 2 }

    var plain: [NSAttributedString.Key: Any] {
        [.font: Typography.sourceFont, .foregroundColor: UIColor(palette.ink), .baselineOffset: Self.lift, .paragraphStyle: Self.style(lead: 0)]
    }

    /// 行首有 `lead` 个空格的一行。空格画一半宽，深缩进在窄屏上不把句子挤断（文件里的空格一个不动）；折下来的缩到这一行自己的缩进再进两格。
    /// 行高定死一种：中英文混着、半宽的空格都不让哪一行高出一截。
    private static func style(lead: Int) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle(), cell = ("0" as NSString).size(withAttributes: [.font: Typography.sourceFont]).width
        style.headIndent = (CGFloat(lead) / 2 + 2) * cell
        (style.minimumLineHeight, style.maximumLineHeight) = (Typography.sourceLineHeight, Typography.sourceLineHeight)
        return style
    }

    func colors(_ mark: Mark) -> (ground: UIColor, edge: UIColor) {
        switch mark {
        case .sent: (UIColor(palette.diffAdded), UIColor(palette.replied))
        case .unsent: (UIColor(palette.signatureWash), UIColor(palette.signature))
        }
    }

    /// 改过的那几行垫的底，从行号右边一直到页边；左沿那一道宽 `edge`。`rows` 是那几行占的上下。
    static func ground(_ rows: CGRect, in width: CGFloat) -> CGRect { CGRect(x: gutter - Spacing.item, y: rows.minY, width: width - gutter + Spacing.item, height: rows.height) }
    static let edge = Spacing.hair

    private func color(_ kind: CodeInk.Kind) -> UIColor {
        switch kind {
        case .comment: UIColor(palette.ink3)
        case .string: UIColor(palette.replied)
        case .keyword: UIColor(palette.thinkingInk(0.5))
        case .number: UIColor(palette.waiting)
        case .type: UIColor(palette.signature)
        }
    }

    func painted(_ text: String, only lines: NSRange? = nil) -> NSMutableAttributedString {
        let painted = NSMutableAttributedString(string: text, attributes: plain), whole = text as NSString
        for run in ink?.runs(text) ?? [] where lines.map({ NSIntersectionRange($0, run.range).length > 0 }) ?? true {
            painted.addAttribute(.foregroundColor, value: color(run.kind), range: run.range)
        }
        let half = Typography.sourceFont.withSize(Typography.sourceFont.pointSize / 2), end = lines.map(NSMaxRange) ?? whole.length
        var styles: [Int: NSParagraphStyle] = [:], at = lines?.location ?? 0
        while at < end {
            let line = whole.lineRange(for: NSRange(location: at, length: 0))
            var lead = 0
            while lead < line.length, [32, 9].contains(whole.character(at: line.location + lead)) { lead += 1 }
            if lead > 0 {
                let style = styles[lead] ?? Self.style(lead: lead)
                styles[lead] = style
                painted.addAttribute(.font, value: half, range: NSRange(location: line.location, length: lead))
                painted.addAttribute(.paragraphStyle, value: style, range: line)
            }
            at = NSMaxRange(line)
        }
        return painted
    }

    /// 行号与这一行的字坐在同一条线上。
    func number(_ line: Int, marked: Bool, at top: CGFloat) {
        let code = Typography.sourceFont, font = Typography.lineNumberFont, right = NSMutableParagraphStyle()
        right.alignment = .right
        ("\(line)" as NSString).draw(
            in: CGRect(x: 0, y: top + Self.lift + code.ascender - font.ascender, width: Self.gutter - Spacing.group, height: font.lineHeight),
            withAttributes: [.font: font, .foregroundColor: UIColor(marked ? palette.ink2 : palette.ink3), .paragraphStyle: right])
    }

    /// 从第 `first` 行起画一小块，排法与代码页一样（TextKit 1）；画不全的那一行不画。
    func draw(_ text: String, from first: Int, marks: [ClosedRange<Int>], _ mark: Mark, in size: CGSize) {
        let storage = NSTextStorage(attributedString: painted(text)), layout = NSLayoutManager(), whole = text as NSString, colors = colors(mark)
        let column = NSTextContainer(size: CGSize(width: size.width - Self.gutter - Self.margin, height: .greatestFiniteMagnitude))
        column.lineFragmentPadding = 0
        layout.addTextContainer(column)
        storage.addLayoutManager(layout)
        var line = first - 1, shown = NSRange()
        layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) { rows, _, _, glyphs, stop in
            guard rows.maxY <= size.height else { return stop.pointee = true }
            let at = layout.characterIndexForGlyph(at: glyphs.location), opens = at == 0 || whole.character(at: at - 1) == 10
            if opens { line += 1 }
            let marked = marks.contains { $0.contains(line) }
            if marked {
                var ground = Self.ground(rows, in: size.width)
                colors.ground.setFill()
                UIRectFill(ground)
                ground.size.width = Self.edge
                colors.edge.setFill()
                UIRectFill(ground)
            }
            if opens { number(line, marked: marked, at: rows.minY) }
            shown = NSUnionRange(shown, glyphs)
        }
        layout.drawGlyphs(forGlyphRange: shown, at: CGPoint(x: Self.gutter, y: 0))
    }
}
#endif
