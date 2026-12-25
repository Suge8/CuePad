import SwiftUI

extension Text {
    /// 会折行的说明字：末行不孤零零剩一个字、一个英文词，把结尾的两个字粘在一起换行。粘进去的是看不见的字符，读屏念原文；
    /// 可选中的字不用它，复制会把那个字符带走（命令贴进终端就跑不了）。
    init(unwidowed text: String) { self = Text(verbatim: Widow.joined(text)).accessibilityLabel(text) }

    init(unwidowed dotted: Dotted) { self = Text(verbatim: Widow.joined(dotted.visible)).accessibilityLabel(dotted.spoken) }
}

private nonisolated enum Widow {
    static func joined(_ text: String) -> String {
        guard let last = text.lastIndex(where: { $0.isLetter || $0.isNumber }), last > text.startIndex else { return text }
        let before = text.index(before: last)
        if text[last].isASCII { return joinedWord(text) }
        if text[before] == " " { return text.replacingCharacters(in: before...before, with: noBreakSpace) }
        guard text[before].isLetter || text[before].isNumber else { return text }
        return text.replacingCharacters(in: last...last, with: wordJoiner + String(text[last]))
    }

    private static let noBreakSpace = "\u{00A0}"
    private static let wordJoiner = "\u{2060}"

    private static func joinedWord(_ text: String) -> String {
        guard let space = text.lastIndex(of: " ") else { return text }
        let before = text[..<space].reversed().prefix(while: isWordChar), after = text[text.index(after: space)...]
        guard isWord(before), after.allSatisfy(isWordChar), isWord(after) else { return text }
        return text.replacingCharacters(in: space...space, with: noBreakSpace)
    }

    private static func isWordChar(_ c: Character) -> Bool { c.isASCII && !c.isWhitespace }

    private static func isWord(_ s: some Sequence<Character>) -> Bool { s.contains { $0.isLetter || $0.isNumber } }
}
