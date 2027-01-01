import SwiftUI

/// iOS 的 `Text` 排一次版的耗时随段数乘全串长度增长：iPhone 17 模拟器上 8000 字 176 段的一个 `Text` 排一次 1.7 秒，同样的字逐段排 34 毫秒，
/// 一段 8000 字也只要 26 毫秒；一条长回答整串一个 `Text` 时，会话页一打开就把主线程占住好几秒，宽度每变一次（推入转场里就有几次）再排一遍。
/// Mac 的排版与段数无关（同一条 8000 字 6 毫秒），整串一个 `Text`，一条回答、一颗气泡里能跨段拖选。
/// 分开排与整串排一样高：段与段之间隔的就是行距；空段（Markdown 的段距行、空行）是一个带着那个换行字体的空格。
/// 看着它出来的（`UnveiledRuns`）照同样的分法（`pieces`）排。
struct Paragraphs: View {
    let text: AttributedString
    @ScaledMetric private var lineSpacing: CGFloat
    var lineLimit: Int?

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
            let pieces = Self.pieces(text)
            GroundedColumn(codes: Self.codes(pieces[...]), spacing: lineSpacing) {
                ForEach(pieces.indices, id: \.self) { Text(pieces[$0].text).lineSpacing(lineSpacing).selectable() }
            }
            #endif
        }
    }

    /// 一份 `Text`：`starts` 是里面各段从整段话的第几个字起（UTF-16）
    typealias Piece = (text: AttributedString, starts: [Int])

    /// 分成几份来排。iOS 一段一份。Mac 整串一份，正在说的攒够六百字另起一份：来一小截只重排、重画最后那一份；一段一份的话视图太多，说到七千字时主线程错过的刷新多两倍。
    static func pieces(_ text: AttributedString, speaking: Bool = false) -> [Piece] {
        #if os(macOS)
        split(text, every: speaking ? 600 : .max)
        #else
        split(text, every: 0)
        #endif
    }

    /// 各个代码块占哪几份。Mac 上一份里有字有代码，从这里认不出来（`CodeGrounds`）。
    static func codes(_ pieces: ArraySlice<Piece>) -> [Range<Int>] {
        #if os(macOS)
        []
        #else
        pieces.indices.reduce(into: []) { codes, index in
            guard pieces[index].text.runs.first?[CodeBlockKey.self] == true else { return }
            if codes.last?.upperBound == index { codes[codes.count - 1] = codes[codes.count - 1].lowerBound..<index + 1 } else { codes.append(index..<index + 1) }
        }
        #endif
    }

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

    /// 几段并成一份：攒够 `size` 个字另起一份，0 是一段一份。从哪断开只看前面的字，后面再来字时排好的几份不变。
    private static func split(_ text: AttributedString, every size: Int) -> [Piece] {
        let characters = text.characters
        var pieces: [Piece] = [], from = text.startIndex, starts = [0], at = 0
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
