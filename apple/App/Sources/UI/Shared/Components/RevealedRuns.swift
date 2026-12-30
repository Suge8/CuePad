import SwiftUI

/// 里面有话还在出字（`RevealedRuns`）
nonisolated struct StillRevealing: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// 出字中的一段从整段话的第几个字起；不在出字的没有。
nonisolated struct RevealStart: LayoutValueKey {
    static let defaultValue: Int? = nil
}

/// 表格这类整块淡入的：淡完就停。
struct FadingRun: View {
    let run: MarkdownText.Run
    let offset: Int
    let clock: RevealClock
    @State private var shownAt: Double?

    var body: some View {
        TimelineView(.animation(paused: shownAt == clock.settles)) { context in
            let progress = clock.progress(offset, at: context.date.timeIntervalSinceReferenceDate) ?? 0
            RunView(run: run).opacity(progress)
                .onChange(of: progress >= 1, initial: true) { _, done in if done { shownAt = clock.settles } }
        }
    }
}

#if os(iOS)
/// iPhone、iPad 上出字中的一条（Mac 上是 `UnveiledRuns`）：显完（正在说的那句等下一截时笔尖呼吸，不呼吸的话也一样）就停。
/// 出字那一层盖在一份不出字、排到同一处（`Extent`）的占位上：SwiftUI 里逐帧换内容的视图会让它上面每一层重新量尺寸，
/// 直到整栏对话（三个会话流式输出时主线程四成花在这里）；盖在上面的那一层不参与量尺寸，占位只在来字、出到新的一块或新的一段时才变。
/// 出到哪一块、哪一段（`reached`）由一个只算位置的时钟隔 `Motion.Reveal.step` 报一次；每块正文自己出字（`RevealingText`），逐帧的活只跟还在长的那几行有关，
/// 已经显完的前面那些行定住不动：逐帧排版、重画整段时回答越长越贵。一条约 8000 字的回答一截一截说出来、说到 3000 字起量 40 秒
/// （前台、真实库副本，与整段逐帧画的写法交替各 3 次中位数），主线程指令 485G → 221G；掉帧两边一样（380 对 377）。
struct RevealedRuns: View {
    let runs: [MarkdownText.Run]
    let clock: RevealClock
    let speaking: Bool
    @LoopsPlay private var play
    @State private var settledAt: Double?
    @State private var reached: Extent?
    @State private var grown = 0.0

    /// 字落到几成
    private func share(at t: Double) -> Double { clock.length == 0 ? 1 : clock.head(t + Motion.Reveal.step) / Double(clock.length) }

    private struct Extent: Equatable {
        var runs: Int
        var paragraphs: Int?
    }

    var body: some View {
        let still = clock.settles + (speaking ? Motion.Reveal.develop : RevealClock.linger)
        let offsets = Self.offsets(runs)
        let extent = reached.map { Extent(runs: min($0.runs, runs.count), paragraphs: $0.paragraphs) } ?? self.extent(offsets, at: Date.now.timeIntervalSinceReferenceDate)
        VStack(alignment: .leading, spacing: Spacing.item) {
            ForEach(0..<extent.runs, id: \.self) { index in
                if case .prose(let text) = runs[index] {
                    Paragraphs(text, lineSpacing: Typography.readingLineSpacing).first(index == extent.runs - 1 ? extent.paragraphs : nil)
                } else {
                    RunView(run: runs[index])
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .hidden()
        .modifier(GrowsByLine(share: grown))
        .overlay(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: Spacing.item) {
                ForEach(0..<extent.runs, id: \.self) { index in
                    let paragraphs = index == extent.runs - 1 ? extent.paragraphs : nil
                    if case .prose(let text) = runs[index] {
                        Paragraphs(text, lineSpacing: Typography.readingLineSpacing)
                            .first(paragraphs, revealing: .init(offset: offsets[index], clock: clock, speaking: speaking, play: play))
                            .passage(runs, at: index)
                    } else {
                        FadingRun(run: runs[index], offset: offsets[index], clock: clock)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .background {
            TimelineView(.animation(minimumInterval: Motion.Reveal.step, paused: settledAt == still && !(speaking && play == .going))) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                Color.clear.onChange(of: self.extent(offsets, at: t), initial: true) { _, now in reached = now }
                    .onChange(of: share(at: t), initial: true) { _, now in grown = now }
            }
        }
        .preference(key: StillRevealing.self, value: settledAt != still && Date.now.timeIntervalSinceReferenceDate < still)
        .task(id: still) {
            guard (try? await Task.sleep(for: .seconds(max(0, still - Date.now.timeIntervalSinceReferenceDate)))) != nil else { return }
            settledAt = still
        }
    }

    /// 排到下一次再看（`Motion.Reveal.step`）之前会出到的地方。
    private func extent(_ offsets: [Int], at t: Double) -> Extent {
        let head = clock.head(t + Motion.Reveal.step), shown = offsets.prefix { Double($0) < head }.count
        guard shown > 0, case .prose(let text) = runs[shown - 1] else { return Extent(runs: shown) }
        return Extent(runs: shown, paragraphs: Paragraphs.shown(text, from: offsets[shown - 1], head: head))
    }

    private static func offsets(_ runs: [MarkdownText.Run]) -> [Int] {
        var at = 0
        return runs.map { run in
            defer { at += run.length }
            return at
        }
    }
}

/// 气泡跟着字一行一行长高：一上来就占满整条的话，上面的先被整屏推走，留一大块还没有字的底。
private struct GrowsByLine: ViewModifier {
    let share: Double
    @ScaledMetric(relativeTo: .body) private var line = Typography.readingLineSpacing + 21

    func body(content: Content) -> some View { Rows(share: share, line: line) { content } }

    private struct Rows: Layout {
        let share: Double
        let line: CGFloat

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let full = subviews[0].sizeThatFits(proposal), rows = max(1, (full.height / line).rounded())
            guard share < 1 else { return full }
            return CGSize(width: full.width, height: min(full.height, min(rows, (share * rows).rounded(.down) + 1) * full.height / rows))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }
}

/// 一块正文里出字的那几段：各段的 `Text` 本身只画已经冷却成墨的行（`RevealingText`），上面盖几格画布逐帧画还在长的行与笔尖（`RevealPainter`）。
/// 两层按整段话里的位置分工（`RevealPage.inked`：它之前的字都已冷却），不按行数：宽度一变行就重排，按位置分不会缺字、也不会提前露字。
/// 画布不一段一张：一行代码就是一段，追字时二十多张一起逐帧换画面，主线程一秒里有几百毫秒在等渲染服务登记。
/// 选字、读屏都在 `Text` 上，画布不接点按；这一块的字全冷却了、笔尖不在这里或停着不呼吸，画布的时钟就停。
struct RevealingColumn<Rows: View>: View {
    /// 第一个字、最后一个字之后的位置，都按整段话数（UTF-16）。
    let start: Int
    let end: Int
    let source: RevealSource
    @ViewBuilder let rows: (RevealPage) -> Rows
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var scale
    @State private var page = RevealPage()
    @State private var stillAt: Still?

    private struct Still: Equatable {
        let settles: Double
        let end: Int
        let breathing: Bool
    }

    var body: some View {
        let still = Still(settles: source.clock.settles, end: end, breathing: source.speaking && source.play == .going)
        rows(page)
            .overlay(alignment: .topLeading) {
                TimelineView(.animation(paused: stillAt == still)) { context in
                    let painter = painter(at: context.date.timeIntervalSinceReferenceDate), lines = page.lines.all
                    let settled = lines.prefix { Double($0.base + $0.high) < painter.frame.developed }
                    ZStack(alignment: .topLeading) {
                        ForEach(RevealPainter.tiles(over: lines, inked: page.inked), id: \.self) { top in
                            Canvas { [page, inked = page.inked] canvas, size in painter.draw(page.lines.all, inked: inked, from: top, on: canvas, size: size) }
                                .frame(height: RevealPainter.tile)
                                .offset(y: top)
                        }
                    }
                    .padding(-RevealPainter.bleed)
                    .onChange(of: settled.last?.end ?? 0, initial: true) { _, end in page.inked = end }
                    .onChange(of: settled.count == lines.count && !lines.isEmpty && (!painter.penHere || source.speaking && !still.breathing), initial: true) { _, done in
                        if done { stillAt = still }
                    }
                }
                .allowsHitTesting(false)
                .readerHidden(true)
            }
    }

    private func painter(at t: Double) -> RevealPainter {
        RevealPainter(
            frame: RevealFrame(clock: source.clock, t: t, speaking: source.speaking, breathes: source.play != .still), start: start, end: end,
            cell: Halftone.cell(scale: scale), hot: palette.thinkingHigh, warm: palette.thinkingMid)
    }
}

/// 一块正文出字出到哪：`inked` 之前的字都已冷却成墨。
@Observable final class RevealPage {
    var inked = 0
    @ObservationIgnored let lines = RevealLines()
}

/// 出字中的一段：只画已经冷却成墨的行（`SettledLines`），还在长的由上面那一层画（`RevealingColumn`）。
struct RevealingText: View {
    let text: AttributedString
    let lineSpacing: CGFloat
    let start: Int
    let end: Int
    let page: RevealPage

    var body: some View {
        Text(text).lineSpacing(lineSpacing).selectable()
            .textRenderer(SettledLines(inked: min(max(page.inked, start), end), start: start, end: end, lines: page.lines))
            .layoutValue(key: RevealStart.self, value: start)
    }
}

/// 出字的那份话：这一块在整段话里从哪起，共用的时钟，在不在说、笔尖怎么放。
nonisolated struct RevealSource {
    let offset: Int
    let clock: RevealClock
    let speaking: Bool
    let play: LoopPlay
}

/// 出字的 `Text` 本身：只画整行都在 `inked` 之前的行（画法同不出字），顺手记下排好的行（`RevealLines`）。
/// `inked` 只在又有一行冷却下来时变，这一层一秒重画几次，不逐帧排版、重画整段。
nonisolated struct SettledLines: TextRenderer {
    let inked: Int
    let start: Int
    let end: Int
    let lines: RevealLines

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        let rows = lines.store(layout, starts: [start], end: end), settled = rows.filter { $0.end <= inked }
        guard !settled.isEmpty else { return }
        RevealPainter.pin(rows.reduce(CGRect.null) { $0.union($1.rect) }, in: context)
        for row in settled { context.draw(row.line) }
    }
}
#endif
