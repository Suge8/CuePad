import NaturalLanguage
import SwiftUI

extension Text {
    /// 会折行的说明字：末行不孤零零剩一个字、一个英文词，把结尾的两个字粘在一起换行；标点后面只有一小截的（「推荐合。」）整截一起换，不从词中间断开。
    /// 粘进去的是看不见的字符，读屏念原文；可选中的字不用它，复制会把那个字符带走（命令贴进终端就跑不了）。
    init(unwidowed text: String) { self = Text(verbatim: Widow.joined(text)).accessibilityLabel(text) }

    init(unwidowed dotted: Dotted) { self = Text(verbatim: Widow.joined(dotted.visible)).accessibilityLabel(dotted.spoken) }
}

extension Text {
    /// 大字换行时不把一个词拆到两行（「怎」「么」）：词里的汉字粘在一起。英文词本来就不拆，命令里不会多出字符，可选中的字也能用。
    init(wholeWords text: String) { self = Text(verbatim: WholeWords.joined(text)).accessibilityLabel(text) }
}

private nonisolated enum WholeWords {
    static func joined(_ text: String) -> String {
        let words = NLTokenizer(unit: .word)
        words.string = text
        let found = words.tokens(for: text.startIndex..<text.endIndex)
        // 一小句开头、结尾单独的一个字跟着旁边的词走（「，等你定」「（包子讲）」）：不孤零零挂在行尾、行首
        var kept: [Range<String.Index>] = []
        for (index, word) in found.enumerated() {
            if let last = kept.last, last.upperBound == word.lowerBound {
                let opens = text[last].count == 1 && kept.dropLast().last?.upperBound != last.lowerBound
                let closes = text[word].count == 1 && (index + 1 == found.count || found[index + 1].lowerBound != word.upperBound)
                if opens || closes {
                    kept[kept.count - 1] = last.lowerBound..<word.upperBound
                    continue
                }
            }
            kept.append(word)
        }
        var joined = "", end = text.startIndex
        for word in kept {
            joined += text[end..<word.lowerBound]
            joined += text[word].contains(where: \.isASCII) ? String(text[word]) : text[word].map(String.init).joined(separator: Widow.wordJoiner)
            end = word.upperBound
        }
        return joined + text[end...]
    }
}

nonisolated enum Widow {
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
    static let wordJoiner = "\u{2060}"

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
