import CueText
import SwiftUI

/// Pi 回答的 Markdown 渲染（块见 `MarkdownBlock`）：相邻的非表格块排成**一段**带属性的文字（`AttributedString`），交给 `Paragraphs`——
/// Mac 上是一个 `Text`，一条回答的段落、列表、标题、引用、代码块是一个选择单元：双击选词、三击选段、⌘A、拖着连选、右键复制都是系统的文字选择，
/// 不用每块各开一套；iOS 上逐段一个 `Text`（整串一个时排版随段数成倍变慢，见 `Paragraphs`）。表格单独一块、整张横向滚，自己可选（一格一个选择单元，选不到表格外；
/// 表格前后的正文是两段，也不连在一起）。
/// `Text` 只认字体、颜色、底色、链接、下划线这类行内属性，不认段落缩进与段距，所以结构用字符摆：块与块之间隔一个小字号的空行当段距，
/// 列表项是缩进的空格加序号，引用前一个竖条字符，代码块是等宽字、标上 `CodeBlockKey`，底下由 `CodeGround` 垫一整块；回答里列表项折行时回到左边，不悬挂缩进：
/// 悬挂缩进要每项一个视图（`Text` 不认段落样式的 headIndent，Xcode 27 实测），Mac 上一条回答就不能连着拖选了，连选更要紧。
/// 文字可选（`selectable()`）给每个 `Text` 多一个交互视图与一份 TextKit 版面，约占滚动一帧的一成半到两成半；表格一格一个，表格多的回答每帧更贵。
/// 否决的方案：gonzalezreal/textual 0.5.0（能跨块选择，但 macOS 上整段排进一帧的短回答选不上，上游修复 #71 没合；内容更新时选区崩溃 #87；
/// 还带数学公式与语法高亮两个用不到的依赖）。
struct MarkdownText: View, Equatable {
    nonisolated enum Style: Equatable { case reply, document }

    let source: String
    var notes: [ReplyNote] = []
    /// 等他定的那一句（`MarkdownBlock.ask`）：画上底色，跳过去停在它那里（`AskSpot`）。
    var ask: String?
    var style = Style.reply
    /// 看着时新来的字一个个显出来（`Reveal`）。
    var reveal: RevealRole?
    @Environment(\.palette) private var palette
    @Environment(\.revealLedger) private var revealLedger
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.source == rhs.source && lhs.notes == rhs.notes && lhs.ask == rhs.ask && lhs.style == rhs.style && lhs.reveal == rhs.reveal
    }

    static func proseTexts(_ source: String) -> [String] {
        Run.of(source, Palette(dark: false), notes: [], style: .reply).compactMap { run in
            if case .prose(let text) = run { String(text.characters) } else { nil }
        }
    }

    var body: some View {
        let (runs, asked) = Run.of(source, palette, notes: notes, style: style).marking(ask, palette)
        if let clock = revealClock(runs) {
            RevealedRuns(runs: runs, clock: clock, speaking: reveal == .speaking)
        } else {
            VStack(alignment: .leading, spacing: Spacing.item) {
                ForEach(Array(runs.enumerated()), id: \.offset) { index, run in RunView(run: run).passage(runs, at: index).askSpot(asked, in: runs, at: index) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func revealClock(_ runs: [Run]) -> RevealClock? {
        guard let reveal, let revealLedger, !reduceMotion else { return nil }
        return revealLedger.clock(for: source, length: runs.reduce(0) { $0 + $1.length }, role: reveal, at: Date.now.timeIntervalSinceReferenceDate)
    }

    enum Run {
        case prose(AttributedString)
        case table(MarkdownBlock)
        case code(MarkdownBlock)
        case list([MarkdownBlock])

        /// 出字时占几个字（UTF-16）：表格、单独成块的代码与列表整块淡入，按它们的字数占时间。
        var length: Int {
            switch self {
            case .prose(let text): text.characters.reduce(0) { $0 + $1.utf16.count }
            case .table(let block), .code(let block): block.revealLength
            case .list(let items): items.reduce(0) { $0 + $1.revealLength }
            }
        }

        static func of(_ source: String, _ palette: Palette, notes: [ReplyNote], style: Style) -> [Run] {
            var runs: [Run] = []
            var pending: [MarkdownBlock] = []
            var prose = 0
            var items: [MarkdownBlock] = []
            func flushList() {
                guard !items.isEmpty else { return }
                runs.append(.list(items))
                items = []
            }
            func flushProse() {
                guard !pending.isEmpty else { return }
                var text = MarkdownText.attributed(pending, palette, style: style)
                for note in notes where note.run == prose { MarkdownText.mark(note, in: &text, palette) }
                runs.append(.prose(text))
                prose += 1
                pending = []
            }
            func flush() {
                flushList()
                flushProse()
            }
            for block in MarkdownBlock.parse(source) {
                if case .table = block.content {
                    flush()
                    runs.append(.table(block))
                } else if style == .document, case .code = block.content {
                    flush()
                    runs.append(.code(block))
                } else if style == .document, block.isList {
                    flushProse()
                    items.append(block)
                } else {
                    flushList()
                    pending.append(block)
                }
            }
            flush()
            return runs
        }
    }

    static func attributed(_ blocks: [MarkdownBlock], _ palette: Palette, style: Style = .reply) -> AttributedString {
        func styled(_ source: String, font: Font, color: Color) -> AttributedString {
            var text = inline(source, palette)
            for run in text.runs where run.font == nil { text[run.range].font = font }
            text.foregroundColor = color
            return text
        }
        func newline(gap: CGFloat? = nil) -> AttributedString {
            var line = AttributedString("\n")
            line.font = Typography.gap(1)
            guard let gap else { return line }
            var spacer = AttributedString("\n")
            spacer.font = Typography.gap(gap)
            return line + spacer
        }
        var result = AttributedString()
        var previous: MarkdownBlock?
        for block in blocks {
            if let previous {
                if previous.isCode || block.isCode { result += newline(gap: Spacing.group) }
                else if previous.isList && block.isList { result += newline() }
                else if case .heading = block.content { result += newline(gap: Spacing.item) }
                else { result += newline(gap: Spacing.hair) }
            }
            previous = block
            // 列表里的代码块占满一栏，不跟着缩进：缩进只加得到头一行上
            if !block.isCode || block.startsItem {
                var lead = AttributedString(block.textIndent)
                lead.font = Typography.reading
                lead.foregroundColor = palette.ink3
                result += lead
                if block.isCode { result += newline(gap: Spacing.group) }
            }
            switch block.content {
            case .paragraph(let text): result += styled(text, font: Typography.reading, color: palette.ink)
            case .heading(let level, let text):
                result += styled(text, font: Self.heading(level, style), color: palette.ink)
            case .quote(let text):
                var bar = AttributedString("▎ ")
                bar.font = Typography.reading
                bar.foregroundColor = palette.ink3
                result += bar + styled(text, font: Typography.reading, color: palette.ink2)
            case .code(let code):
                var block = AttributedString(code)
                block.font = Typography.code
                block.foregroundColor = palette.ink
                block[CodeBlockKey.self] = true
                result += block
            case .rule:
                var rule = AttributedString("———")
                rule.font = Typography.reading
                rule.foregroundColor = palette.hair
                result += rule
            case .table: break
            }
        }
        return result
    }

    private static func heading(_ level: Int, _ style: Style) -> Font {
        switch (style, level) {
        case (.document, 1): Typography.documentTitle
        case (.document, 2): Typography.documentHeading
        case (.document, 3), (.reply, ...2): Typography.readingHeading
        default: Typography.readingBold
        }
    }

    private static func mark(_ note: ReplyNote, in text: inout AttributedString, _ palette: Palette) {
        guard let range = Range(note.range, in: text), String(text[range].characters) == note.quote else { return }
        text[range].backgroundColor = palette.selection
        text[range].underlineStyle = Text.LineStyle(pattern: .dot, color: palette.signature)
        text[range].link = note.url
    }

    static func inline(_ text: String, _ palette: Palette) -> AttributedString {
        styledInline(AttributedString(inlineMarkdown: text), palette)
    }

    static func styledInline(_ text: AttributedString, _ palette: Palette) -> AttributedString {
        var string = text
        for run in string.runs {
            if run.link != nil { string[run.range].underlineStyle = .single }
            if run.inlinePresentationIntent?.contains(.code) == true {
                string[run.range].backgroundColor = palette.fill
                string[run.range].font = Typography.inlineCode
            }
        }
        return string
    }
}

private extension MarkdownBlock {
    var isCode: Bool { if case .code = content { true } else { false } }

    var revealLength: Int {
        switch content {
        case .paragraph(let text), .heading(_, let text), .quote(let text), .code(let text): text.utf16.count
        case .table(let table): (table.header + table.rows.joined()).reduce(0) { $0 + $1.utf16.count }
        case .rule: 1
        }
    }
}

extension View {
    @ViewBuilder func passage(_ runs: [MarkdownText.Run], at index: Int) -> some View {
        if case .prose(let text) = runs[index] {
            picksPassage(text, run: runs[..<index].count { if case .prose = $0 { true } else { false } })
        } else {
            self
        }
    }
}

/// 等他定的那一句在回答里的位置：第几块正文、其中哪几个字。
struct AskedRange: Equatable {
    let run: Int
    let range: NSRange
}

extension [MarkdownText.Run] {
    /// 给等他定的那一句画上底色，交回它在哪。同一句话出现几次时是最后那次。
    func marking(_ ask: String?, _ palette: Palette) -> (runs: Self, asked: AskedRange?) {
        guard let ask else { return (self, nil) }
        for index in indices.reversed() {
            guard case .prose(var text) = self[index], let range = text.range(of: ask, options: .backwards) else { continue }
            text[range].backgroundColor = palette.repliedWash
            var runs = self
            runs[index] = .prose(text)
            return (runs, AskedRange(run: index, range: NSRange(range, in: text)))
        }
        return (self, nil)
    }
}

/// 跳到等他定的那一句时滚动区按它找（`ChatFollow.Landing.ask`）：正文是整段的 `Text`，里面的一句没有自己的视图，照它排出来的位置垫一块。
enum AskSpot { static let id = "ask" }

extension View {
    @ViewBuilder func askSpot(_ asked: AskedRange?, in runs: [MarkdownText.Run], at index: Int) -> some View {
        if let asked, asked.run == index, case .prose(let text) = runs[index] { modifier(AskMark(text: text, range: asked.range)) } else { self }
    }
}

private struct AskMark: ViewModifier {
    let text: AttributedString
    let range: NSRange
    @Environment(\.chatSeeksAsk) private var seeking

    func body(content: Content) -> some View {
        content.overlayPreferenceValue(Text.LayoutKey.self) { layouts in
            // 报的位置滚动时每帧都变，只在往它那里跳的时候照着算
            if seeking {
                GeometryReader { proxy in
                    let line = Passage(text, layouts.map { ($0.layout, proxy[$0.origin]) }).bounds(of: range)
                    if !line.isNull {
                        VStack(spacing: 0) {
                            Color.clear.frame(height: max(0, line.minY))
                            Color.clear.frame(height: line.height).id(AskSpot.id)
                        }
                    }
                }
                .allowsHitTesting(false)
            }
        }
    }
}

struct RunView: View {
    let run: MarkdownText.Run
    var paragraphs: Int?
    /// 出字时整块淡入的表格、代码块、列表淡到几成。
    var fade = 1.0
    @Environment(\.palette) private var palette
    @Environment(\.readingColumnBleeds) private var columnBleeds

    var body: some View {
        switch run {
        case .prose(let text):
            Paragraphs(text, lineSpacing: Typography.readingLineSpacing, paragraphs: paragraphs)
        case .table(let block):
            if case .table(let table) = block.content {
                ScrollView(.horizontal) { MarkdownBlockFrame(block: block) { MarkdownTableView(table: table).selectable() } }
                    .scrollIndicatorsFlash(onAppear: true)
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .scrollClipDisabled(columnBleeds)
                    .modifier(MoreToTheRight(enabled: !columnBleeds))
                    .opacity(fadeIn)
            }
        case .list(let items):
            ListRows(items: items).opacity(fadeIn)
        case .code(let block):
            if case .code(let code) = block.content {
                MarkdownBlockFrame(block: block) {
                    ScrollView(.horizontal) {
                        Text(verbatim: code).font(Typography.code).foregroundStyle(palette.ink).fixedSize().alwaysSelectable()
                            .padding(ChatBlock.inset)
                    }
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .background(palette.fill, in: ChatBlock.shape)
                }
                .opacity(fadeIn)
            }
        }
    }

    private var fadeIn: Double { fade }
}

private struct ListRows: View {
    let items: [MarkdownBlock]
    @Environment(\.palette) private var palette
    @ScaledMetric(relativeTo: .body) private var marker: CGFloat = 24

    var body: some View {
        VStack(alignment: .leading, spacing: Typography.readingLineSpacing) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                if let list = item.list.last {
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text(verbatim: list.marker).font(Typography.reading).foregroundStyle(palette.ink3)
                            .frame(width: marker, alignment: .leading)
                            .opacity(item.startsItem ? 1 : 0).readerHidden(!item.startsItem)
                        Text(MarkdownText.attributed([MarkdownBlock(content: item.content)], palette, style: .document))
                            .lineSpacing(Typography.readingLineSpacing).selectable()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(item.depth) * marker)
                }
            }
        }
        .padding(.vertical, Spacing.item)
    }
}

nonisolated enum ChatBlock {
    static let inset = Spacing.group
    static var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.block) }
}

struct MarkdownTableView: View {
    let table: MarkdownTable
    var images: [String: CGImage] = [:]
    var exporting = false
    @Environment(\.palette) private var palette

    private static let cellWidth: CGFloat = 240

    var body: some View {
        let shape = ChatBlock.shape
        Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow { cells(table.header, header: true) }
            ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                Rectangle().fill(palette.hair).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                GridRow { cells(row, header: false) }
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(palette.hair))
        // 表格的宽只由各格定（每格最宽 `cellWidth`）：横向滚动区量高度时不给宽（按理想宽排），摆放时却可能给可见宽——
        // 长对话首次打开时就是这样，各列被挤窄、格里换行，画出来比量好的高，压到下面的回答上，滚一下重排才好。
        // 不接受给的宽，量与摆就是同一张表
        .fixedSize(horizontal: true, vertical: false)
    }

    private func cells(_ texts: [String], header: Bool) -> some View {
        ForEach(Array(texts.enumerated()), id: \.offset) { column, text in
            let alignment = table.alignments[column]
            CappedWidth(cap: Self.cellWidth) {
                MarkdownMediaView(source: text, images: images, exporting: exporting)
                    .font(header ? Typography.secondaryBold : Typography.secondary)
                    .foregroundStyle(palette.ink)
                    .multilineTextAlignment(alignment.text)
            }
            .padding(.horizontal, ChatBlock.inset).padding(.vertical, Spacing.item)
            .frame(maxWidth: .infinity, maxHeight: header ? .infinity : nil, alignment: alignment.frame)
            .background(header ? palette.fill : .clear)
            .gridColumnAlignment(alignment.horizontal)
        }
    }
}

private extension MarkdownTable.Alignment {
    var horizontal: HorizontalAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    var frame: Alignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    var text: TextAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}

private struct MoreToTheRight: ViewModifier {
    var enabled = true
    @State private var more = false

    private static let width: CGFloat = 24

    func body(content: Content) -> some View {
        if enabled { faded(content) } else { content }
    }

    private func faded(_ content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.x + geometry.containerSize.width < geometry.contentSize.width - 1
            } action: { _, more in
                self.more = more
            }
            .mask {
                HStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, more ? .clear : .black], startPoint: .leading, endPoint: .trailing)
                        .frame(width: Self.width)
                }
            }
    }
}
