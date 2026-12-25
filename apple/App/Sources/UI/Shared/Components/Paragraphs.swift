import SwiftUI

/// iOS 的 `Text` 排一次版的耗时随段数乘全串长度增长：iPhone 17 模拟器上 8000 字 176 段的一个 `Text` 排一次 1.7 秒，同样的字逐段排 34 毫秒，
/// 一段 8000 字也只要 26 毫秒；一条长回答整串一个 `Text` 时，会话页一打开就把主线程占住好几秒，宽度每变一次（推入转场里就有几次）再排一遍。
/// Mac 的排版与段数无关（同一条 8000 字 6 毫秒），整串一个 `Text`，一条回答、一颗气泡里能跨段拖选。
/// 分开排与整串排一样高：段与段之间隔的就是行距；空段（Markdown 的段距行、空行）是一个带着那个换行字体的空格。
/// 出字时（`revealing`，这段文字的起点在整段话里的位置与时钟）只排到出字到的那一段为止，那一段整段排好、没出到的字不画（`RevealingText`）：
/// 段在出字时不再重排（iOS 的 `Text` 排一段时整段权衡断点，段长一个字前面几行的断点就跟着变），高度一段一段长。
struct Paragraphs: View {
    let text: AttributedString
    @ScaledMetric private var lineSpacing: CGFloat
    var lineLimit: Int?
    var revealing: RevealSource?
    /// 只排前几段、不出字：出字那一层底下占位的那一份（`RevealedRuns`），与出字的同样排法、同样高。
    var paragraphs: Int?
    @Environment(\.palette) private var palette

    init(
        _ text: AttributedString, lineSpacing: CGFloat = 0, lineLimit: Int? = nil, revealing: RevealSource? = nil, paragraphs: Int? = nil
    ) {
        self.text = text
        _lineSpacing = ScaledMetric(wrappedValue: lineSpacing, relativeTo: .body)
        self.lineLimit = lineLimit
        self.revealing = revealing
        self.paragraphs = paragraphs
    }

    init(verbatim text: String, lineSpacing: CGFloat = 0, lineLimit: Int? = nil) {
        self.init(AttributedString(text), lineSpacing: lineSpacing, lineLimit: lineLimit)
    }

    var body: some View {
        if let lineLimit {
            Text(Self.prefix(text, paragraphs: lineLimit)).lineSpacing(lineSpacing).lineLimit(lineLimit).selectable()
        } else if let revealing {
            revealed(revealing)
        } else {
            whole
        }
    }

    @ViewBuilder private var whole: some View {
        #if os(macOS)
        let text = paragraphs.map { Self.prefix(text, paragraphs: $0) } ?? text, plain = Text(text).lineSpacing(lineSpacing).selectable()
        if let ground = CodeGround(under: text, fill: palette.fill) { plain.textRenderer(GroundedText(ground: ground)) } else { plain }
        #else
        column(Self.paragraphs(text).prefix(paragraphs ?? .max)) { _, paragraph in Text(paragraph).lineSpacing(lineSpacing).selectable() }
        #endif
    }

    @ViewBuilder private func revealed(_ source: RevealSource) -> some View {
        let starts = Self.starts(text).map { source.offset + $0 }
        let shown = min(paragraphs ?? starts.count, starts.count)
        let end = (shown < starts.count ? starts[shown] - 1 : source.offset + text.characters.reduce(0) { $0 + $1.utf16.count })
        #if os(macOS)
        let text = Self.prefix(text, paragraphs: shown)
        RevealingText(
            text: text, lineSpacing: lineSpacing, starts: Array(starts.prefix(shown)), end: end, source: source, ground: CodeGround(under: text, fill: palette.fill))
        #else
        column(Self.paragraphs(text).prefix(shown)) { index, paragraph in
            RevealingText(text: paragraph, lineSpacing: lineSpacing, starts: [starts[index]], end: index + 1 < shown ? starts[index + 1] - 1 : end, source: source)
        }
        #endif
    }

    #if os(iOS)
    /// 从上往下一段一个；同一个代码块的几段排在一起，底下垫一整块。
    private func column(_ paragraphs: ArraySlice<AttributedString>, @ViewBuilder row: @escaping (Int, AttributedString) -> some View) -> some View {
        VStack(alignment: .leading, spacing: lineSpacing) {
            ForEach(Self.blocks(paragraphs), id: \.lowerBound) { block in
                if Self.isCode(paragraphs[block.lowerBound]) {
                    VStack(alignment: .leading, spacing: lineSpacing) { ForEach(block, id: \.self) { row($0, paragraphs[$0]) } }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background { ChatBlock.shape.fill(palette.fill).padding(-Spacing.item) }
                } else {
                    row(block.lowerBound, paragraphs[block.lowerBound])
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private static func isCode(_ paragraph: AttributedString) -> Bool { paragraph.runs.first?[CodeBlockKey.self] == true }

    /// 相邻的代码段归成一组，别的一段一组。
    private static func blocks(_ paragraphs: ArraySlice<AttributedString>) -> [Range<Int>] {
        var blocks: [Range<Int>] = [], follows = false
        for index in paragraphs.indices {
            let code = isCode(paragraphs[index])
            blocks.append((code && follows ? blocks.removeLast().lowerBound : index)..<index + 1)
            follows = code
        }
        return blocks
    }
    #endif

    /// 出字到 `head` 时排到第几段。
    static func shown(_ text: AttributedString, from offset: Int, head: Double) -> Int {
        shown(starts(text).map { offset + $0 }, head: head)
    }

    private static func shown(_ starts: [Int], head: Double) -> Int { max(1, starts.prefix { Double($0) < head }.count) }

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

    #if os(iOS)
    private static func paragraphs(_ text: AttributedString) -> [AttributedString] {
        let characters = text.characters
        var result: [AttributedString] = []
        var start = text.startIndex
        for index in characters.indices where endsParagraph(characters[index]) {
            let next = characters.index(after: index)
            result.append(start == index
                ? AttributedString(" ", attributes: text[index..<next].runs.first!.attributes)
                : AttributedString(text[start..<index]))
            start = next
        }
        if start < text.endIndex { result.append(AttributedString(text[start...])) }
        return result
    }
    #endif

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
