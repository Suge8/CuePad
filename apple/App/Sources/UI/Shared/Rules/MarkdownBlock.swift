import CueText
import Foundation

nonisolated struct MarkdownBlock: Equatable, Sendable {
    enum Content: Equatable, Sendable {
        case paragraph(String), heading(level: Int, text: String), quote(String), code(String), table(MarkdownTable), rule
    }
    struct ListItem: Equatable, Sendable {
        let marker: String
        let contentIndent: Int
    }
    let content: Content
    var list: [ListItem] = []
    var startsItem = false
    var isList: Bool { !list.isEmpty }
    var depth: Int { max(0, list.count - 1) }
    var textIndent: String {
        guard let item = list.last else { return "" }
        return String(repeating: "\u{2003}\u{2003}", count: depth) + (startsItem ? item.marker : String(repeating: " ", count: item.marker.count)) + "\u{2002}"
    }

    static func firstPlainLine(_ source: String) -> String? {
        func first(_ text: String) -> String? {
            text.split(whereSeparator: \.isNewline).lazy.map { String($0).inlinePlain.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        }
        var line: String?, heading: String?
        _ = parse(source) { block in
            switch block.content {
            case .paragraph(let text), .quote(let text): line = first(text)
            case .heading(_, let text): heading = heading ?? first(text)
            case .table, .code, .rule: break
            }
            return line == nil
        }
        return line ?? heading
    }

    /// 这段回答问他的那一句：最后一个问句所在那一节（标题分节）的第一个问句。只看正文里问的，引号里引的、代码、表格、引用不算；没有问句是 nil。
    static func question(in source: String) -> String? {
        var section: String?, asked: String?
        for block in parse(source) {
            switch block.content {
            case .heading, .rule: section = nil
            case .paragraph(let text):
                guard let first = firstQuestion(text.inlinePlain) else { continue }
                section = section ?? first
                asked = section
            case .quote, .code, .table: break
            }
        }
        return asked
    }

    private static func firstQuestion(_ text: String) -> String? {
        var start = text.startIndex
        for index in text.indices where "。！!？?；\n".contains(text[index]) {
            let next = text.index(after: index), after = next < text.endIndex ? text[next] : " "
            // 半角问号后面紧跟着字的是网址里的
            guard text[index] == "？" || text[index] == "?" && (after.isWhitespace || !after.isASCII) else {
                if text[index] != "?" { start = next }
                continue
            }
            if !"”」』\"’".contains(after) { return text[start...index].trimmingCharacters(in: .whitespaces) }
            start = next
        }
        return nil
    }

    static func plainText(_ source: String) -> String {
        parse(source).map { block in
            switch block.content {
            case .paragraph(let text), .heading(_, let text): text.inlinePlain
            case .quote(let text): plainText(text)
            case .code(let text): text
            case .table(let table): ([table.header] + table.rows).map { $0.map(\.inlinePlain).joined(separator: " ") }.joined(separator: "\n")
            case .rule: ""
            }
        }.joined(separator: "\n")
    }
}
