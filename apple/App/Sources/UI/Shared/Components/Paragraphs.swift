import SwiftUI

/// iOS 的 `Text` 排一次版的耗时随段数乘全串长度增长：iPhone 17 模拟器上 8000 字 176 段的一个 `Text` 排一次 1.7 秒，同样的字逐段排 34 毫秒，
/// 一段 8000 字也只要 26 毫秒；一条长回答整串一个 `Text` 时，会话页一打开就把主线程占住好几秒，宽度每变一次（推入转场里就有几次）再排一遍。
/// Mac 的排版与段数无关（同一条 8000 字 6 毫秒），整串一个 `Text`，一条回答、一颗气泡里能跨段拖选。
/// 分开排与整串排一样高：段与段之间隔的就是行距；空段（Markdown 的段距行、空行）是一个带着那个换行字体的空格。
/// iOS 上出字时（`revealing`，这段文字的起点在整段话里的位置与时钟）只排到出字到的那一段为止，那一段整段排好、没出到的字不画（`RevealingText`）：
/// 段在出字时不再重排（iOS 的 `Text` 排一段时整段权衡断点，段长一个字前面几行的断点就跟着变），高度一段一段长；显完的段换回普通的 `Text`。
/// Mac 上整串一次排好，出字时从上往下揭开（`UnveiledRuns`）。
struct Paragraphs: View {
    let text: AttributedString
    @ScaledMetric private var lineSpacing: CGFloat
    var lineLimit: Int?
    #if os(iOS)
    private var revealing: RevealSource?
    private var paragraphs: Int?
    #endif

    init(_ text: AttributedString, lineSpacing: CGFloat = 0, lineLimit: Int? = nil) {
        self.text = text
        _lineSpacing = ScaledMetric(wrappedValue: lineSpacing, relativeTo: .body)
        self.lineLimit = lineLimit
    }

    init(verbatim text: String, lineSpacing: CGFloat = 0, lineLimit: Int? = nil) {
        self.init(AttributedString(text), lineSpacing: lineSpacing, lineLimit: lineLimit)
    }

    var body: some View {
        if let lineLimit {
            Text(Self.prefix(text, paragraphs: lineLimit)).lineSpacing(lineSpacing).lineLimit(lineLimit).selectable()
        } else {
            #if os(macOS)
            Text(text).lineSpacing(lineSpacing).selectable().background { CodeGrounds(under: text, lineSpacing: lineSpacing) }
            #else
            if let revealing {
                revealed(revealing)
            } else {
                column(Self.paragraphs(text).prefix(paragraphs ?? .max)) { _, paragraph in Text(paragraph).lineSpacing(lineSpacing).selectable() }
            }
            #endif
        }
    }

    #if os(iOS)
    /// 只排前几段：在出字（`source`），或是垫在出字那一层底下占位的那一份（`RevealedRuns`），不画、与出字的同样高。
    func first(_ paragraphs: Int?, revealing source: RevealSource? = nil) -> Self {
        var first = self
        (first.paragraphs, first.revealing) = (paragraphs, source)
        return first
    }

    private func revealed(_ source: RevealSource) -> some View {
        let rows = Self.paragraphs(text), starts = Self.starts(text).map { source.offset + $0 }
        let shown = min(paragraphs ?? starts.count, starts.count)
        let end = (shown < starts.count ? starts[shown] - 1 : source.offset + text.utf16.count)
        let developed = source.clock.developed(Date.now.timeIntervalSinceReferenceDate)
        return RevealingColumn(start: source.offset, end: end, source: source) { page in
            column(rows.prefix(shown), lines: page.lines) { index, paragraph in
                let end = index + 1 < shown ? starts[index + 1] - 1 : end
                if Double(end) + 1 < developed {
                    Text(paragraph).lineSpacing(lineSpacing).selectable()
                } else {
                    RevealingText(text: paragraph, lineSpacing: lineSpacing, start: starts[index], end: end, page: page)
                }
            }
        }
    }

    /// 从上往下一段一个。
    private func column(
        _ paragraphs: ArraySlice<AttributedString>, lines: RevealLines? = nil, @ViewBuilder row: @escaping (Int, AttributedString) -> some View
    ) -> some View {
        GroundedColumn(codes: Self.codes(paragraphs), spacing: lineSpacing, lines: lines) {
            ForEach(paragraphs.indices, id: \.self) { row($0, paragraphs[$0]) }
        }
        .accessibilityElement(children: .combine)
    }

    /// 同一个代码块的几段挨在一起。
    private static func codes(_ paragraphs: ArraySlice<AttributedString>) -> [Range<Int>] {
        paragraphs.indices.reduce(into: []) { codes, index in
            guard paragraphs[index].runs.first?[CodeBlockKey.self] == true else { return }
            if codes.last?.upperBound == index { codes[codes.count - 1] = codes[codes.count - 1].lowerBound..<index + 1 } else { codes.append(index..<index + 1) }
        }
    }

    /// 出字到 `head` 时排到第几段。
    static func shown(_ text: AttributedString, from offset: Int, head: Double) -> Int {
        max(1, starts(text).prefix { Double(offset + $0) < head }.count)
    }

    private static func paragraphs(_ text: AttributedString) -> [AttributedString] { split(text, every: 0).map(\.text) }
    #endif

    /// 单独排的一截（`end` 停在它后面那个换行上）：末尾是空行的补一个带着那个换行字体的空格，不然少排一行、或排成别的高。
    static func row(_ text: AttributedString, _ range: Range<AttributedString.Index>) -> AttributedString {
        let characters = text.characters, body = AttributedString(text[range])
        guard range.upperBound < text.endIndex, range.isEmpty || endsParagraph(characters[characters.index(before: range.upperBound)]) else { return body }
        return body + AttributedString(" ", attributes: text[range.upperBound..<characters.index(after: range.upperBound)].runs.first!.attributes)
    }

    /// 行分隔符（U+2028，网页里抄来的字常带）在 `Text` 里只换行、不另起一段。
    private static func endsParagraph(_ character: Character) -> Bool { character.isNewline && character != "\u{2028}" }

    /// 每段的起点（UTF-16）：段与段之间隔一个换行。
    static func starts(_ text: AttributedString) -> [Int] {
        var starts = [0], at = 0
        for character in text.characters {
            at += character.utf16.count
            if endsParagraph(character) { starts.append(at) }
        }
        return starts
    }

    /// 几段并成一份来排：攒够 `size` 个字另起一份，0 是一段一份。从哪断开只看前面的字，后面再来字时排好的几份不变。`starts`：里面各段从整段话的第几个字起（UTF-16）。
    static func split(_ text: AttributedString, every size: Int) -> [(text: AttributedString, starts: [Int])] {
        let characters = text.characters
        var pieces: [(text: AttributedString, starts: [Int])] = [], from = text.startIndex, starts = [0], at = 0
        for index in characters.indices {
            let character = characters[index]
            at += character.utf16.count
            guard endsParagraph(character) else { continue }
            if at - starts[0] > size {
                pieces.append((row(text, from..<index), starts))
                (from, starts) = (characters.index(after: index), [at])
            } else {
                starts.append(at)
            }
        }
        if from < text.endIndex { pieces.append((AttributedString(text[from...]), starts)) }
        return pieces
    }

    private static func prefix(_ text: AttributedString, paragraphs count: Int) -> AttributedString {
        let characters = text.characters
        var seen = 0
        for index in characters.indices where endsParagraph(characters[index]) {
            seen += 1
            if seen == count { return AttributedString(text[..<index]) }
        }
        return text
    }
}

/// 叠着的几份字照同一个宽来排，大小随头一份：另排一份看不见的来定位时用。
/// `overlay`、`background` 给的是头一份排完的宽（最长那一行），iOS 的 `Text` 整段权衡断点，宽窄一点就可能折在别处（Xcode 27 实测，百次里三次）。
struct LaidAlike: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { subviews[0].sizeThatFits(proposal) }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews { view.place(at: bounds.origin, proposal: proposal) }
    }
}
