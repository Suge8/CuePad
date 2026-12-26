import SwiftUI

extension Text {
    /// 会折行的说明字：末行不孤零零剩一个字、一个英文词，把结尾的两个字粘在一起换行；标点后面只有一小截的（「推荐合。」）整截一起换，不从词中间断开。
    /// 粘进去的是看不见的字符，读屏念原文；可选中的字不用它，复制会把那个字符带走（命令贴进终端就跑不了）。
    init(unwidowed text: String) { self = Text(verbatim: Widow.joined(text)).accessibilityLabel(text) }

    init(unwidowed dotted: Dotted) { self = Text(verbatim: Widow.joined(dotted.visible)).accessibilityLabel(dotted.spoken) }
}

private nonisolated enum Widow {
    static func joined(_ text: String) -> String {
        guard let last = text.lastIndex(where: isWritten), last > text.startIndex else { return text }
        let before = text.index(before: last)
        if text[last].isASCII { return joinedWord(text) }
        if text[before] == " " { return text.replacingCharacters(in: before...before, with: noBreakSpace) }
        guard isWritten(text[before]) else { return text }
        let clause = text[...last].lastIndex { !isWritten($0) }.map(text.index(after:)) ?? text.startIndex
        let start = text.distance(from: clause, to: last) < shortClause ? clause : before
        return text.replacingCharacters(in: start...last, with: text[start...last].map(String.init).joined(separator: wordJoiner))
    }

    private static let shortClause = 5
    private static let noBreakSpace = "\u{00A0}"
    private static let wordJoiner = "\u{2060}"

    private static func joinedWord(_ text: String) -> String {
        guard let space = text.lastIndex(of: " ") else { return text }
        let before = text[..<space].reversed().prefix(while: isWordChar), after = text[text.index(after: space)...]
        guard isWord(before), after.allSatisfy(isWordChar), isWord(after) else { return text }
        return text.replacingCharacters(in: space...space, with: noBreakSpace)
    }

    private static func isWordChar(_ c: Character) -> Bool { c.isASCII && !c.isWhitespace }

    private static func isWord(_ s: some Sequence<Character>) -> Bool { s.contains(where: isWritten) }

    private static func isWritten(_ c: Character) -> Bool { c.isLetter || c.isNumber }
}
