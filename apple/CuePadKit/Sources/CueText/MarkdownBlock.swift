import Foundation

public struct MarkdownBlock: Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        case paragraph(String), heading(level: Int, text: String), quote(String), code(String), table(MarkdownTable), rule
        /// 上面那一行写到的文件，挨着的几份是一组
        case works([WorkReference])
    }
    public struct ListItem: Equatable, Sendable {
        public let marker: String
        public let contentIndent: Int
    }
    public let content: Content
    public var list: [ListItem]
    public var startsItem: Bool

    public init(content: Content, list: [ListItem] = [], startsItem: Bool = false) {
        self.content = content
        self.list = list
        self.startsItem = startsItem
    }

    public var isList: Bool { !list.isEmpty }
    public var depth: Int { max(0, list.count - 1) }
    public var textIndent: String {
        guard let item = list.last else { return "" }
        return String(repeating: "\u{2003}\u{2003}", count: depth) + (startsItem ? item.marker : String(repeating: " ", count: item.marker.count)) + "\u{2002}"
    }

    public static func firstPlainLine(_ source: String) -> String? {
        func first(_ text: String) -> String? {
            let lines = text.split(whereSeparator: \.isNewline).map(String.init)
            let titled = lines.count > 1 && MarkdownBlock(content: .paragraph(lines[0])).title != nil
            return lines.dropFirst(titled ? 1 : 0).lazy.map { $0.inlinePlain.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        }
        var line: String?, heading: String?
        _ = parse(source) { block in
            switch block.content {
            case _ where block.title != nil: heading = heading ?? block.title
            case .paragraph(let text), .quote(let text): line = first(text)
            case .heading, .table, .code, .rule, .works: break
            }
            return line == nil
        }
        return line ?? heading
    }

    /// 头一句；只是应一声的（「没有。」「收到。」），连同下一句。
    public static func firstSentence(_ source: String) -> String? {
        guard let line = firstPlainLine(source) else { return nil }
        let told = line.index(line.startIndex, offsetBy: 5, limitedBy: line.endIndex) ?? line.endIndex
        guard let end = line[told...].firstIndex(where: { "。！？!?".contains($0) }) else { return line }
        return String(line[...end])
    }

    /// 开头几行连成一行，跳过代码与表格；锁屏通知收起时四行上下，再长系统自己截。
    public static func opening(_ source: String) -> String? {
        var opening = ""
        _ = parse(source) { block in
            let text: String? = switch block.content {
            case .paragraph(let text), .heading(_, let text): text.inlinePlain
            case .quote(let text): Self.opening(text)
            case .code, .table, .rule, .works: nil
            }
            for word in (text ?? "").split(whereSeparator: \.isWhitespace) { opening += (opening.isEmpty ? "" : " ") + word }
            return opening.count < openingLimit
        }
        return opening.isEmpty ? nil : opening.clipped(openingLimit)
    }

    private static let openingLimit = 160

    public static func plainText(_ source: String) -> String {
        parse(source).map { block in
            switch block.content {
            case .paragraph(let text), .heading(_, let text): text.inlinePlain
            case .quote(let text): plainText(text)
            case .code(let text): text
            case .table(let table): ([table.header] + table.rows).map { $0.map(\.inlinePlain).joined(separator: " ") }.joined(separator: "\n")
            case .rule: ""
            case .works(let works): works.map(\.name).joined(separator: "\n")
            }
        }.joined(separator: "\n")
    }
}
