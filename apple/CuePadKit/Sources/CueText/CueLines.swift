import Foundation

public enum CueLines {
    static func isTitleLine(_ line: String) -> Bool { !text(of: line).isEmpty }

    static func contentLines(_ stored: String) -> [String] {
        stored.components(separatedBy: "\n").map(text(of:)).filter { !$0.isEmpty }
    }

    public static func taskLines(_ stored: String) -> [String] {
        contentLines(stored).map(stripListMarker).filter { !$0.isEmpty }
    }

    static func text(of line: String) -> String {
        guard !CueFormat.isRule(line) else { return "" }
        var text = line
        if CueFormat.hasAttachments(line) { text = CueFormat.parse(line).map(\.shownText).joined() }
        let object = String(UnicodeScalar(CueFormat.objectCharacter)!)
        return text.replacingOccurrences(of: object, with: "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    public static func split(_ stored: String) -> (title: String, rest: String?) {
        var lines = stored.components(separatedBy: "\n")
        guard let index = lines.firstIndex(where: isTitleLine) else { return (stored, nil) }
        let heading = lines.remove(at: index)
        let rest = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let hasContent = !contentLines(rest).isEmpty || !CueFormat.attachmentKeys(in: rest).isEmpty
        return (heading, hasContent ? rest : nil)
    }

    public static func joined(title: String, rest: String?) -> String {
        guard let rest, !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return title }
        return title + "\n" + rest
    }

    /// 改名：只换标题那一行的字。那一行里的图和文件不是名字，留在正文最前面；一行字都没有（只有图）时，名字加在它上面。
    public static func renamed(_ stored: String, to title: String) -> String {
        let (heading, rest) = split(stored)
        let kept = CueFormat.serialize(CueFormat.parse(heading).map { token in
            if case .text(let text) = token { .text(text.filter(\.isNewline)) } else { token }
        })
        return joined(title: title, rest: [kept, rest ?? ""].filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    private static func stripListMarker(_ line: String) -> String {
        line.replacing(/^(?:[-*•]|\d+[.)])\s+/, with: "", maxReplacements: 1)
            .replacing(/^\[[ xX]?\]\s*/, with: "", maxReplacements: 1)
            .trimmingCharacters(in: .whitespaces)
    }
}

public enum CueName {
    public static let limit = 24

    public static func width(_ text: String) -> Int {
        text.reduce(0) { sum, character in sum + (character.unicodeScalars.contains(where: isWide) ? 2 : 1) }
    }

    public static func clipped(_ text: String) -> String {
        guard width(text) > limit else { return text }
        var kept = "", used = 1
        for character in text {
            used += width(String(character))
            guard used <= limit else { break }
            kept.append(character)
        }
        return kept.trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func isWide(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isIdeographic || scalar.properties.isEmojiPresentation { return true }
        switch scalar.value {
        case 0x1100...0x115F, 0x2E80...0x303F, 0x3040...0x33FF, 0xAC00...0xD7A3, 0xFE30...0xFE4F, 0xFF00...0xFF60, 0xFFE0...0xFFE6: return true
        default: return false
        }
    }
}

public struct CueSummary: Equatable, Sendable {
    static let previewLimit = 240
    public static let snippetLead = 12

    public var title: String
    public var preview: String
    public var linkHost: String?

    public init(_ stored: String, inline: (String) -> String = { $0 }) {
        var lines = Lines(rest: Substring(stored))
        title = inline(Self.title(from: &lines))
        var paragraph: [String] = []
        while let line = lines.next() {
            if !line.isEmpty {
                paragraph.append(line)
            } else if !paragraph.isEmpty {
                break
            }
        }
        preview = String(inline(paragraph.joined(separator: "\n")).replacingOccurrences(of: "\n", with: " ").prefix(Self.previewLimit))
        linkHost = stored.range(of: "http").flatMap { stored[$0.lowerBound...].firstMatch(of: /https?:\/\/[^\s\/?#)\]]+/) }
            .flatMap { URL(string: String($0.output))?.host() }
            .map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 }
    }

    public static func title(of stored: String) -> String {
        var lines = Lines(rest: Substring(stored))
        return title(from: &lines)
    }

    /// 标题那一行去掉 Markdown 记号后的字（引用、列表的行首记号，行内的强调、代码、链接）：名字按它显示（`TaskName`）。
    /// 每次读会话列表、Cue 页头都给每件事算一次，不用正则（Swift 的正则字面量每次求值都重新编译）。
    public static func plainTitle(of stored: String) -> String {
        var line = Substring(title(of: stored))
        while let rest = droppingLeadingMark(line) { line = rest }
        return String(line).inlinePlain.trimmingCharacters(in: .whitespaces)
    }

    /// 行首的一个引用、列表或编号记号：`>` 连同后面的空白；`-`、`*`、`+` 后至少一个空白，可再带一个勾选框；数字后跟 `.` 或 `)` 再至少一个空白。
    private static func droppingLeadingMark(_ line: Substring) -> Substring? {
        guard let first = line.first else { return nil }
        if first == ">" { return line.dropFirst().drop(while: \.isWhitespace) }
        if "-*+".contains(first) {
            guard line.dropFirst().first?.isWhitespace == true else { return nil }
            let rest = line.dropFirst().drop(while: \.isWhitespace)
            guard rest.first == "[" else { return rest }
            var box = rest.dropFirst()
            if let mark = box.first, " xX".contains(mark) { box = box.dropFirst() }
            return box.first == "]" ? box.dropFirst().drop(while: \.isWhitespace) : rest
        }
        let digits = line.prefix { $0.isNumber }
        let after = line.dropFirst(digits.count)
        guard !digits.isEmpty, let mark = after.first, mark == "." || mark == ")", after.dropFirst().first?.isWhitespace == true else { return nil }
        return after.dropFirst().drop(while: \.isWhitespace)
    }

    private static func title(from lines: inout Lines) -> String {
        while let line = lines.next() {
            if !line.isEmpty { return stripHeading(line) }
        }
        return ""
    }

    private struct Lines: IteratorProtocol {
        var rest: Substring?

        mutating func next() -> String? {
            guard let current = rest else { return nil }
            let end = current.firstIndex(of: "\n")
            rest = end.map { current[current.index(after: $0)...] }
            return CueLines.text(of: String(current[..<(end ?? current.endIndex)]))
        }
    }

    public static func snippet(_ stored: String, matching terms: [String], whole: Bool = false) -> String {
        let body = rest(stored, separator: whole ? "\n" : " ")
        let hit = terms.filter { !$0.isEmpty }.compactMap { body.range(of: $0, options: .caseInsensitive)?.lowerBound }.min()
        guard let hit, body.distance(from: body.startIndex, to: hit) > snippetLead else { return whole ? body : CueSummary(stored).preview }
        let tail = body[body.index(hit, offsetBy: -snippetLead)...]
        return "…" + (whole ? tail : tail.prefix(previewLimit))
    }

    private static func rest(_ stored: String, separator: String = "\n") -> String {
        CueLines.contentLines(stored).dropFirst().joined(separator: separator)
    }

    private static func stripHeading(_ line: String) -> String {
        let rest = line.drop { $0 == "#" }
        return rest.count < line.count ? rest.trimmingCharacters(in: .whitespaces) : line
    }
}

extension String {
    public func clipped(_ limit: Int) -> String {
        count <= limit ? self : String(prefix(limit - 1)) + "…"
    }

    /// 留开头与结尾、截掉中间：回答的结论在开头，要他定的多半在结尾。
    public func clippedMiddle(_ limit: Int) -> String {
        let cut = "\n…\n", head = limit / 2
        return count <= limit ? self : prefix(head) + cut + suffix(limit - head - cut.count)
    }

    public var firstLine: String? {
        split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
    }
}
