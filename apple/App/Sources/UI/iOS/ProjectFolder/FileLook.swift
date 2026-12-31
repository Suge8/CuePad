#if os(iOS)
import CueEditor
import CueText
import SwiftUI
import UIKit

/// 一份此刻的字，连同改了哪几处。行号认的就是这一份字，所以两样总放在一起走。
nonisolated struct FileVersion: Equatable, Sendable {
    var text = ""
    var changes: [TextChange] = []
    /// 在那一处删掉了：字是项目文件夹里还留着的
    var gone = false
}

/// 一份文字画成什么样。代码有行号，等宽字、上色、折行的缩进；Markdown 同灵感那个编辑器（`CueEditorTheme.decorate`）。
/// 文件页（`FileTextView`）与「刚改过」那几张纸同一份，纸上看到的就是点开以后的样子。
struct FileLook {
    /// 一行的记号：Mac 上刚改过的是绿的，他改了没发的是蓝的（发到了，蓝的就变绿），原来有、现在没了的是红的
    enum Mark: Int { case sent, unsent, gone }

    /// 行号那一栏多宽，正文从它右边起
    static let gutter: CGFloat = 40
    /// 垫的底左沿那一道多宽
    static let edge = Spacing.hair

    let palette: Palette
    let size: DynamicTypeSize
    let isProse: Bool
    private let ink: CodeInk?
    private let theme: CueEditorTheme

    init(_ path: String, _ palette: Palette, _ size: DynamicTypeSize) {
        isProse = Self.isProse(path)
        (ink, self.palette, self.size) = (isProse ? nil : CodeInk(path), palette, size)
        theme = .editor(palette, horizontalInset: Spacing.page, maxTextWidth: Spacing.reading).scaled(for: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size)))
    }

    nonisolated static func isProse(_ path: String) -> Bool { ["md", "markdown"].contains((path as NSString).pathExtension.lowercased()) }

    func looks(like other: Self) -> Bool { palette.dark == other.palette.dark && palette.highContrast == other.palette.highContrast && size == other.size }

    /// 正文离左右沿多远
    func sides(in width: CGFloat) -> (left: CGFloat, right: CGFloat) {
        guard isProse else { return (Self.gutter, Spacing.block) }
        let side = theme.horizontalInset(forWidth: width)
        return (side, side)
    }

    // MARK: 字

    var plain: [NSAttributedString.Key: Any] {
        let row = isProse ? Self.row(theme.font, spacing: theme.lineSpacing) : Self.code(lead: 0)
        return row.merging([.font: isProse ? theme.font : Typography.sourceFont, .foregroundColor: UIColor(palette.ink)]) { $1 }
    }

    /// 一行多高定死一种：中英文混着、半宽的空格都不让哪一行高出一截；取整点，底垫着一行接一行不露缝。
    /// 比字高多出来的上下各分一半：系统全给在字的上面，垫了底就看得出字偏下。
    private static func row(_ font: UIFont, spacing: CGFloat, hang: CGFloat = 0, before: CGFloat = 0) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle(), height = (font.lineHeight + spacing).rounded()
        (style.minimumLineHeight, style.maximumLineHeight, style.headIndent, style.paragraphSpacingBefore) = (height, height, hang, before.rounded())
        return [.paragraphStyle: style, .baselineOffset: (height - font.lineHeight) / 2]
    }

    /// 行首有 `lead` 个空格的一行代码。空格画一半宽，深缩进在窄屏上不把句子挤断（文件里的空格一个不动）；折下来的缩到这一行自己的缩进再进两格。
    private static func code(lead: Int) -> [NSAttributedString.Key: Any] {
        let font = Typography.sourceFont, cell = ("0" as NSString).size(withAttributes: [.font: font]).width
        return row(font, spacing: Typography.sourceLineHeight - font.lineHeight, hang: (CGFloat(lead) / 2 + 2) * cell)
    }

    /// 一行文稿的字上下各空着多少
    var spare: CGFloat { theme.lineSpacing / 2 }

    /// 几道代码围栏：一道管着它底下所有的行
    func fences(in text: String) -> Int { isProse ? CueDecorations(text as NSString).fenceCount : 0 }

    /// `only`：只有这几行要换样子，别的画成什么样不管。
    func painted(_ text: String, only: NSRange? = nil) -> NSMutableAttributedString {
        let painted = NSMutableAttributedString(string: text, attributes: plain), lines = only ?? NSRange(location: 0, length: painted.length)
        if isProse { dress(painted, lines) } else { color(painted, lines) }
        return painted
    }

    private func dress(_ painted: NSMutableAttributedString, _ lines: NSRange) {
        let text = painted.mutableString, rules = CueDecorations(text)
        Self.eachLine(of: text, in: lines) { line in
            let rule = rules.style(ofLine: text.substring(with: line).trimmingCharacters(in: ["\n"]), at: line.location)
            theme.decorate(painted, in: line, as: rule, band: theme.codeBackground)
            let style = painted.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle
            let font = switch rule.kind {
            case .heading: theme.headingFont
            case .fence, .code: theme.codeFont
            case .body, .list, .rule: theme.font
            }
            painted.addAttributes(Self.row(font, spacing: theme.lineSpacing, hang: style?.headIndent ?? 0, before: style?.paragraphSpacingBefore ?? 0), range: line)
        }
    }

    private func color(_ painted: NSMutableAttributedString, _ lines: NSRange) {
        let text = painted.mutableString, half = Typography.sourceFont.withSize(Typography.sourceFont.pointSize / 2)
        for run in ink?.runs(painted.string) ?? [] where NSIntersectionRange(lines, run.range).length > 0 {
            painted.addAttribute(.foregroundColor, value: color(run.kind), range: run.range)
        }
        var styles: [Int: [NSAttributedString.Key: Any]] = [:]
        Self.eachLine(of: text, in: lines) { line in
            var lead = 0
            while lead < line.length, [32, 9].contains(text.character(at: line.location + lead)) { lead += 1 }
            guard lead > 0 else { return }
            let style = styles[lead] ?? Self.code(lead: lead)
            styles[lead] = style
            painted.addAttributes(style, range: line)
            painted.addAttribute(.font, value: half, range: NSRange(location: line.location, length: lead))
        }
    }

    private static func eachLine(of text: NSString, in lines: NSRange, _ body: (NSRange) -> Void) {
        var at = lines.location
        while at < NSMaxRange(lines) {
            let end = text.range(of: "\n", options: .literal, range: NSRange(location: at, length: text.length - at)), next = end.location == NSNotFound ? text.length : NSMaxRange(end)
            body(NSRange(location: at, length: next - at))
            at = next
        }
    }

    private func color(_ kind: CodeInk.Kind) -> UIColor {
        switch kind {
        case .comment: UIColor(palette.ink3)
        case .string: UIColor(palette.replied)
        case .keyword: UIColor(palette.thinkingInk(0.5))
        case .number: UIColor(palette.waiting)
        case .type: UIColor(palette.signature)
        }
    }

    // MARK: 改过的

    /// 没有记号的是代码块
    func colors(_ mark: Mark?) -> (ground: UIColor, edge: UIColor?) {
        switch mark {
        case nil: (theme.codeBackground, nil)
        // 系统把选中的字垫的底画在正文那一层下面，实色会把它盖住
        case .sent: (UIColor(palette.sheer(palette.diffAdded)), UIColor(palette.replied))
        case .unsent: (UIColor(palette.sheer(palette.signatureWash)), UIColor(palette.signature))
        case .gone: (UIColor(palette.sheer(palette.diffRemoved)), UIColor(palette.failure))
        }
    }

    /// 原来有、现在没了的几行：和换上来的 `now` 一样的字淡下去，深的就是没了的。
    func gone(_ change: TextChange, now: [Substring]) -> NSAttributedString {
        // 空行也占一行
        let before = change.before.map { $0.isEmpty ? " " : $0 }, painted = painted(before.joined(separator: "\n"))
        painted.removeAttribute(.cueCodeBand, range: NSRange(location: 0, length: painted.length))
        painted.addAttribute(.foregroundColor, value: UIColor(palette.ink3), range: NSRange(location: 0, length: painted.length))
        var at = 0
        let pairs = before.count == now.count ? zip(before, now).map { ($0, String($1)) } : [(before.joined(separator: "\n"), now.joined(separator: "\n"))]
        for (old, new) in pairs {
            for run in old.utf8.count + new.utf8.count > Self.compared ? [(text: old, differs: true)] : TextMerge.runs(old, beside: new) {
                let range = NSRange(location: at, length: run.text.utf16.count)
                if run.differs { painted.addAttribute(.foregroundColor, value: UIColor(palette.ink2), range: range) }
                at += range.length
            }
            at += 1
        }
        return painted
    }

    /// 再长的不逐词比：多半整段重写了，比了也没几个字是一样的
    private static let compared = 4000

    /// 行号与这一行的字坐在同一条线上。
    func number(_ line: Int, marked: Bool, at corner: CGPoint) {
        let code = Typography.sourceFont, font = Typography.lineNumberFont, right = NSMutableParagraphStyle()
        right.alignment = .right
        ("\(line)" as NSString).draw(
            in: CGRect(x: corner.x, y: corner.y + (Typography.sourceLineHeight - code.lineHeight) / 2 + code.ascender - font.ascender, width: Self.gutter - Spacing.group, height: font.lineHeight),
            withAttributes: [.font: font, .foregroundColor: UIColor(marked ? palette.ink2 : palette.ink3), .paragraphStyle: right])
    }

    /// 从第 `first` 行起画一小块。
    func draw(_ version: FileVersion, from first: Int, _ mark: Mark, in size: CGSize) {
        let storage = NSTextStorage(), layout = FileLayout(self), sides = sides(in: size.width)
        let column = NSTextContainer(size: CGSize(width: size.width - sides.left - sides.right, height: .greatestFiniteMagnitude))
        column.lineFragmentPadding = 0
        layout.first = first
        layout.addTextContainer(column)
        storage.addLayoutManager(layout)
        storage.setAttributedString(painted(version.text))
        layout.show(FileMarks(version, mark, self))
        UIRectClip(CGRect(origin: .zero, size: size))
        let all = layout.glyphRange(for: column), origin = CGPoint(x: sides.left, y: 0)
        layout.drawBackground(forGlyphRange: all, at: origin)
        layout.drawGlyphs(forGlyphRange: all, at: origin)
    }
}
#endif
