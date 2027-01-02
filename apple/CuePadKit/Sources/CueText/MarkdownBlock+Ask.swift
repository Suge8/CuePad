import Foundation

extension MarkdownBlock {
    /// 标题：`#` 写的，或自成一段、整段加粗、不成句的（「**结果**」）。
    var title: String? {
        switch content {
        case .heading(_, let text): return text.inlinePlain
        case .paragraph(let text) where !isList && text.hasPrefix("**"):
            let plain = text.inlinePlain, inner = text.trimmingCharacters(in: ["*", ":", "："])
            return inner.contains("**") || plain.last.map("。！？；.!?".contains) != false || plain.contains(where: \.isNewline) ? nil : plain
        default: return nil
        }
    }

    /// 这段回答要他定的那一句：最后一个有这种话的小节里的第一句。问他的，或说明了等他定的（`handsOver`）；
    /// 「等你定的三件事：」这种领起下文的，是下文的第一句。引号里引的、代码、表格、引用不算；没有是 nil。
    public static func ask(in source: String) -> String? {
        var asked: String?, found = false, leads = false
        for block in parse(source) {
            if let title = block.title {
                (found, leads) = (false, handsOver(title, leading: true))
                continue
            }
            switch block.content {
            case .paragraph(let text):
                let sentences = sentences(text.inlinePlain)
                if leads, let first = sentences.first {
                    leads = false
                    if matches(nothing, in: first) { asked = nil; continue }
                    (asked, found) = (first, true)
                } else if !found, let sentence = sentences.first(where: asks) {
                    leads = leadsOn(sentence)
                    (asked, found) = (sentence, !leads)
                }
            case .rule: (found, leads) = (false, false)
            case .heading, .quote, .code, .table, .works: break
            }
        }
        return asked
    }

    private static func asks(_ sentence: String) -> Bool {
        sentence.last.map("？?".contains) == true || handsOver(sentence, leading: leadsOn(sentence))
    }

    /// 领起下文的；「请告诉我……，例如：」下面是例子，不算。
    private static func leadsOn(_ sentence: String) -> Bool {
        sentence.last.map("：:".contains) == true && !sentence.contains("请告诉我")
    }

    /// 用系统的 `NSRegularExpression`，不用 `Regex`：打开会话的那一下在主线程逐句认，`Regex` 认一段长回答的指令是它的两倍多。
    private static let handing = pattern(
        "(?:等|要|由|请)你(?:本人|自己)?(?:来)?(?:定|决定|选|挑|拍板|确认|点头|批准|允许|同意|验收)(的)?|你(?:来)?定(?=[。；]|$)|等你(?=[：:]|$)|你说[^，。]{1,4}我就|请告诉我|你同意(?:了|的话)")
    private static let handingEnglish = pattern(
        #"\bplease (?:confirm|choose|decide|approve|let me know)|your call|up to you|waiting (?:on|for) you to|need you to (?:decide|choose|confirm|approve)"#, .caseInsensitive)
    private static let declining = pattern("(?:没有|没|不|不用|不需要?|无需|[按替“\"「『])$")
    private static let nothing = pattern("^(?:没有|没|无|暂无|none|nothing)", .caseInsensitive)

    private static func pattern(_ source: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        try! NSRegularExpression(pattern: source, options: options)
    }

    private static func matches(_ pattern: NSRegularExpression, in text: String, _ range: NSRange? = nil) -> Bool {
        pattern.firstMatch(in: text, range: range ?? NSRange(location: 0, length: text.utf16.count)) != nil
    }

    /// 说明了等他定。`leading`：标题或领起下文的一句，只有这里认「要你定的」（别处后面跟「的」是在说一样东西）；
    /// 前面是「没有」「按」「替」这类的、写在引号里的不算。
    private static func handsOver(_ text: String, leading: Bool) -> Bool {
        if matches(handingEnglish, in: text) { return true }
        guard text.contains("你") else { return false }
        return handing.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)).contains { match in
            let before = min(5, match.range.location)
            return !matches(declining, in: text, NSRange(location: match.range.location - before, length: before)) && (leading || match.range(at: 1).location == NSNotFound)
        }
    }

    /// 逐句，连同句末的标点；「你定。」「可以吗？」这样短的单看不知所指，连着上一句。引号里的问号、网址里的问号（半角、后面紧跟着字母数字）不断句。
    private static func sentences(_ text: String) -> [String] {
        var sentences: [Range<String.Index>] = [], start = text.startIndex
        func end(_ next: String.Index) {
            defer { start = next }
            let piece = text[start..<next]
            guard !piece.allSatisfy(\.isWhitespace) else { return }
            if piece.count < 6, let last = sentences.last, last.upperBound == start, text[..<start].last?.isNewline == false {
                sentences[sentences.count - 1] = last.lowerBound..<next
            } else { sentences.append(start..<next) }
        }
        for index in text.indices where "。！!？?；\n".contains(text[index]) {
            let next = text.index(after: index), after = next < text.endIndex ? text[next] : " "
            if text[index] == "?", !after.isWhitespace, after.isASCII { continue }
            if "？?".contains(text[index]), "”」』\"’".contains(after) { continue }
            end(next)
        }
        end(text.endIndex)
        return sentences.map { text[$0].trimmingCharacters(in: .whitespacesAndNewlines) }
    }
}
