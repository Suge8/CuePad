import CueEditor
import SwiftUI

extension Typography {
    #if os(macOS)
    static let readingFont = NSFont.systemFont(ofSize: readingSize)
    static let editorHeadingFont = NSFont.systemFont(ofSize: readingHeadingSize, weight: .semibold)
    static let editorCodeFont = NSFont.monospacedSystemFont(ofSize: codeSize, weight: .regular)
    static let editorCaptionFont = NSFont.systemFont(ofSize: 12)
    static let taskBodyFont = NSFont.systemFont(ofSize: bodySize)
    static let taskTitleFont = NSFont.systemFont(ofSize: 17, weight: .semibold)
    static let taskBody = body
    static let readingParagraph: NSParagraphStyle = {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = readingLineSpacing
        return paragraph
    }()
    #else
    static var readingFont: UIFont { baseFont(.body) }
    static var editorHeadingFont: UIFont { baseFont(.title3, weight: .semibold) }
    static var editorCodeFont: UIFont { baseFont(.footnote, monospaced: true) }
    static var editorCaptionFont: UIFont { baseFont(.caption1) }
    /// 手机上看代码：一行放得下近五十个字符
    static var sourceFont: UIFont { baseFont(.caption1, monospaced: true) }
    static var lineNumberFont: UIFont { baseFont(.caption2, monospaced: true) }
    static var sourceLineHeight: CGFloat { (sourceFont.lineHeight + 4).rounded() }
    static var taskBodyFont: UIFont { baseFont(.callout) }
    static var taskTitleFont: UIFont { baseFont(.title3, weight: .semibold) }
    static let taskBody = Font.callout

    private static func baseFont(_ style: UIFont.TextStyle, weight: UIFont.Weight? = nil, monospaced: Bool = false) -> UIFont {
        var descriptor = UIFontDescriptor.preferredFontDescriptor(withTextStyle: style, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large))
        if monospaced { descriptor = descriptor.withDesign(.monospaced)! }
        if let weight { descriptor = descriptor.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]]) }
        return UIFont(descriptor: descriptor, size: 0)
    }

    static func readingFont(for traits: UITraitCollection) -> UIFont {
        .preferredFont(forTextStyle: .body, compatibleWith: traits)
    }

    static func readingParagraph(for traits: UITraitCollection) -> NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = UIFontMetrics(forTextStyle: .body).scaledValue(for: readingLineSpacing, compatibleWith: traits)
        return paragraph
    }

    /// 排出来同 `Text` 一样高的行：读着的字原地换成输入框时不挪位置。系统的文本视图按一行里最高的字体算行高、再加上字体自带的行间距，
    /// `Text` 两样都不算，含中文的行差三点多，几行下来越错越远。
    static func textParagraph(for traits: UITraitCollection) -> NSParagraphStyle {
        let paragraph = readingParagraph(for: traits).mutableCopy() as! NSMutableParagraphStyle, font = readingFont(for: traits)
        (paragraph.minimumLineHeight, paragraph.maximumLineHeight) = (font.lineHeight, font.lineHeight)
        paragraph.lineSpacing -= font.leading
        return paragraph
    }
    #endif
}
