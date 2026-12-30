import Foundation

/// Agent 说的话里写到的一份文件：`![名字](路径)`，它就摆在写着的那一行底下。路径照原样留着，是哪份文件由有它的那台 Mac 认（`AttachmentFiles.works`）；网址与 CuePad 自己的附件不算。
public struct WorkReference: Hashable, Sendable {
    public let name: String
    public let path: String

    /// 整段话里写到的，按先后；同一份只算一次。
    public static func all(in source: String) -> [Self] { source.contains("![") ? all(in: MarkdownBlock.parse(source)) : [] }

    public static func all(in blocks: [MarkdownBlock]) -> [Self] {
        var seen: Set<String> = []
        return blocks.flatMap(\.works).filter { seen.insert($0.path).inserted }
    }

    /// 一组组文件，各连着上面说到它的那一行；上面没有字的算进上一组。
    public static func told(in source: String) -> [(said: String?, works: [Self])] {
        var told: [(said: String?, works: [Self])] = [], said: String?
        guard source.contains("![") else { return told }
        for block in MarkdownBlock.parse(source) {
            switch block.content {
            case .paragraph(let text), .heading(_, let text), .quote(let text):
                said = text.split(whereSeparator: \.isNewline).last.map { String($0).inlinePlain.trimmingCharacters(in: CharacterSet(charactersIn: "：:，,").union(.whitespaces)) }
            case .works(let works) where said == nil && !told.isEmpty: told[told.count - 1].works += works
            case .works(let works): (told, said) = (told + [(said, works)], nil)
            case .code, .table, .rule: break
            }
        }
        return told
    }

    /// 正说着的那句末尾刚写了半截的：等写完整了再摆，不把路径一个字一个字打出来。
    public static func withoutUnfinished(_ text: String) -> String {
        guard let start = text.range(of: "![", options: .backwards)?.lowerBound, !text[start...].contains(where: \.isNewline), reference(in: text, at: start) == nil,
              text[start...].firstIndex(of: "]").map({ "](".hasPrefix(text[$0...].prefix(2)) }) ?? true else { return text }
        return String(text[..<start])
    }

    /// 一行里的字与写到的文件分开：写在末尾的从字里拿走，夹在中间的留下名字。
    fileprivate static func parted(_ line: String) -> (said: String, works: [Self]) {
        var said = line, end = line.endIndex, found = found(in: line)
        let works = found.map(\.work)
        while let last = found.last, line[last.range.upperBound..<end].allSatisfy(\.isWhitespace) {
            end = last.range.lowerBound
            found.removeLast()
        }
        said.removeSubrange(end...)
        for (range, work) in found.reversed() { said.replaceSubrange(range, with: work.name) }
        return (said, works)
    }

    /// 反引号里的是在说写法，不算。
    private static func found(in line: String) -> [(range: Range<String.Index>, work: Self)] {
        var found: [(range: Range<String.Index>, work: Self)] = [], at = line.startIndex
        while at < line.endIndex {
            if line[at] == "`" {
                let mark = line[at...].prefix { $0 == "`" }
                at = line[mark.endIndex...].range(of: mark)?.upperBound ?? mark.endIndex
            } else if line[at...].hasPrefix("!["), let next = reference(in: line, at: at) {
                found.append(next)
                at = next.range.upperBound
            } else {
                at = line.index(after: at)
            }
        }
        return found
    }

    /// CommonMark 的地址不许有空格；Agent 照文件系统里的路径写，带空格、带括号的都有，所以自己认。
    private static func reference(in text: String, at start: String.Index) -> (range: Range<String.Index>, work: Self)? {
        guard let middle = text[start...].range(of: "]("), !text[start..<middle.lowerBound].contains(where: \.isNewline) else { return nil }
        var depth = 0, close = middle.upperBound
        while close < text.endIndex, !text[close].isNewline, depth > 0 || text[close] != ")" {
            depth += text[close] == "(" ? 1 : text[close] == ")" ? -1 : 0
            close = text.index(after: close)
        }
        guard close < text.endIndex, text[close] == ")", let path = path(text[middle.upperBound..<close]) else { return nil }
        let name = text[text.index(start, offsetBy: 2)..<middle.lowerBound].trimmingCharacters(in: .whitespaces)
        return (start..<text.index(after: close), Self(name: name.isEmpty ? ((path as NSString).lastPathComponent as NSString).deletingPathExtension : name, path: path))
    }

    private static func path(_ destination: Substring) -> String? {
        var path = destination.trimmingCharacters(in: .whitespaces)
        if let title = path.range(of: #"\s+"[^"]*"$"#, options: .regularExpression) { path.removeSubrange(title) }
        if path.hasPrefix("<"), path.hasSuffix(">") { path = String(path.dropFirst().dropLast()) }
        if path.hasPrefix("file://") { return URL(string: path)?.path(percentEncoded: false) ?? String(path.dropFirst(7)) }
        return path.contains("://") || path.hasPrefix("data:") || !path.contains(where: "/.".contains) ? nil : path
    }
}

extension MarkdownBlock {
    var works: [WorkReference] { if case .works(let works) = content { works } else { [] } }

    /// 写到文件的那几行拆开：字归字，文件接在那一行底下，不跟着列表缩进。
    func parted() -> [MarkdownBlock] {
        func parted(_ text: String, _ content: (String) -> Content) -> [MarkdownBlock] {
            guard text.contains("![") else { return [self] }
            var blocks: [MarkdownBlock] = [], lines: [String] = [], starts = startsItem
            func flush() {
                let said = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !said.isEmpty { blocks.append(MarkdownBlock(content: content(said), list: list, startsItem: starts)) }
                (lines, starts) = ([], false)
            }
            for line in text.components(separatedBy: "\n") {
                let (said, works) = WorkReference.parted(line)
                lines.append(said)
                guard !works.isEmpty else { continue }
                flush()
                blocks.append(MarkdownBlock(content: .works(works)))
            }
            flush()
            return blocks
        }
        switch content {
        case .paragraph(let text): return parted(text, Content.paragraph)
        case .quote(let text): return parted(text, Content.quote)
        case .heading(let level, let text): return parted(text) { .heading(level: level, text: $0) }
        case .table(var table):
            var works: [WorkReference] = []
            func said(_ cell: String) -> String {
                guard cell.contains("![") else { return cell }
                let (said, found) = WorkReference.parted(cell)
                works += found
                return said.allSatisfy(\.isWhitespace) ? found.map(\.name).joined(separator: " ") : said
            }
            (table.header, table.rows) = (table.header.map(said), table.rows.map { $0.map(said) })
            return [MarkdownBlock(content: .table(table), list: list, startsItem: startsItem)] + (works.isEmpty ? [] : [MarkdownBlock(content: .works(works))])
        case .code, .rule, .works: return [self]
        }
    }
}
