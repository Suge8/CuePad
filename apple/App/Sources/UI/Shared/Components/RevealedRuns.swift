import SwiftUI

/// 里面有话还在出字（`RevealedRuns`）
nonisolated struct StillRevealing: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// 出字中的一条：显完（正在说的那句等下一截时笔尖呼吸，不呼吸的话也一样）就停；说完、显完了 Mac 上报一声（`done`），换回不出字的那一份。
/// 出字那一层盖在一份不出字、排到同一处（`Extent`）的占位上：SwiftUI 里逐帧换内容的视图会让它上面每一层重新量尺寸，
/// 直到整栏对话（三个会话流式输出时主线程四成花在这里）；盖在上面的那一层不参与量尺寸，占位只在来字、出到新的一块或新的一段时才变。
/// 出到哪一块、哪一段（`reached`）由一个只算位置的逐帧时钟报；每块正文自己出字（`RevealingText`），逐帧的活只跟还在长的那几行有关，
/// 已经显完的前面那些行定住不动：逐帧排版、重画整段时回答越长越贵。一条约 8000 字的回答一截一截说出来、说到 3000 字起量 40 秒
/// （前台、真实库副本，与整段逐帧画的写法交替各 3 次中位数），主线程指令 485G → 221G；掉帧两边一样（380 对 377）。
struct RevealedRuns: View {
    let runs: [MarkdownText.Run]
    let clock: RevealClock
    let speaking: Bool
    /// Mac 上出字时逐段排、平时整串一个，出完当场换回去才能跨段拖选。iPhone、iPad 两时排法一样，不报：换掉会丢了正按着选的字。
    let done: () -> Void
    @LoopsPlay private var breathes
    @State private var settledAt: Double?
    @State private var reached: Extent?

    private struct Extent: Equatable {
        var runs: Int
        var paragraphs: Int?
    }

    var body: some View {
        let still = clock.settles + (speaking ? Motion.Reveal.develop : max(Motion.Reveal.develop, Motion.Reveal.penFade))
        let offsets = Self.offsets(runs)
        let extent = reached.map { Extent(runs: min($0.runs, runs.count), paragraphs: $0.paragraphs) } ?? extent(offsets, head: clock.head(Date.now.timeIntervalSinceReferenceDate))
        VStack(alignment: .leading, spacing: Spacing.item) {
            ForEach(0..<extent.runs, id: \.self) { index in
                RunView(run: runs[index], paragraphs: index == extent.runs - 1 ? extent.paragraphs : nil)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .hidden()
        .overlay(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: Spacing.item) {
                ForEach(0..<extent.runs, id: \.self) { index in
                    let paragraphs = index == extent.runs - 1 ? extent.paragraphs : nil
                    if case .prose(let text) = runs[index] {
                        Paragraphs(text, lineSpacing: Typography.readingLineSpacing, revealing: .init(offset: offsets[index], clock: clock, speaking: speaking, breathes: breathes), paragraphs: paragraphs)
                            .passage(runs, at: index)
                    } else {
                        FadingRun(run: runs[index], offset: offsets[index], clock: clock)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .background {
            TimelineView(.animation(paused: settledAt == still && !(speaking && breathes))) { context in
                Color.clear.onChange(of: self.extent(offsets, head: clock.head(context.date.timeIntervalSinceReferenceDate)), initial: true) { _, now in reached = now }
            }
        }
        .preference(key: StillRevealing.self, value: settledAt != still && Date.now.timeIntervalSinceReferenceDate < still)
        .task(id: still) {
            guard (try? await Task.sleep(for: .seconds(max(0, still - Date.now.timeIntervalSinceReferenceDate)))) != nil else { return }
            settledAt = still
            #if os(macOS)
            if !speaking { done() }
            #endif
        }
    }

    private func extent(_ offsets: [Int], head: Double) -> Extent {
        let shown = offsets.prefix { Double($0) < head }.count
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

/// 出字中的一段：`Text` 本身只画已经冷却成墨的行（`SettledLines`），上面盖一块画布逐帧画还在长的行与笔尖（`RevealPainter`）。
/// 两层按整段话里的位置分工（`inked`：它之前的字都已冷却），不按行数：宽度一变行就重排，按位置分不会缺字、也不会提前露字。
/// 选字、读屏都在 `Text` 上，画布不接点按；这一块的字全冷却了、笔尖也不在这里了，画布的时钟就停。
struct RevealingText: View {
    let text: AttributedString
    let lineSpacing: CGFloat
    /// 第一个字、最后一个字之后的位置，都按整段话数（UTF-16）。
    let start: Int
    let end: Int
    let source: RevealSource
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var scale
    @State private var lines = RevealLines()
    @State private var inked = 0
    @State private var stillAt: Still?

    private struct Still: Equatable {
        let settles: Double
        let end: Int
        let breathing: Bool
    }

    var body: some View {
        let still = Still(settles: source.clock.settles, end: end, breathing: source.speaking && source.breathes)
        Text(text).lineSpacing(lineSpacing).selectable()
            .textRenderer(SettledLines(inked: inked, start: start, lines: lines))
            .overlay(alignment: .topLeading) {
                TimelineView(.animation(paused: stillAt == still)) { context in
                    let painter = painter(at: context.date.timeIntervalSinceReferenceDate)
                    let settled = lines.lines.prefix { Double($0.base + $0.high) < painter.frame.developed }
                    Canvas { canvas, _ in
                        canvas.translateBy(x: RevealPainter.bleed, y: RevealPainter.bleed)
                        painter.draw(lines.lines, inked: inked, in: &canvas)
                    }
                    .padding(-RevealPainter.bleed)
                    .onChange(of: settled.last?.end ?? 0, initial: true) { _, end in inked = end }
                    .onChange(of: settled.count == lines.lines.count && !lines.lines.isEmpty && !painter.penHere, initial: true) { _, done in
                        if done { stillAt = still }
                    }
                }
                .allowsHitTesting(false)
                .readerHidden(true)
            }
    }

    private func painter(at t: Double) -> RevealPainter {
        RevealPainter(
            frame: RevealFrame(clock: source.clock, t: t, speaking: source.speaking, breathes: source.breathes), start: start, end: end,
            cell: Halftone.cell(scale: scale), hot: palette.thinkingHigh, warm: palette.thinkingMid)
    }
}

/// 出字的那份话：这一块在整段话里从哪起，共用的时钟，在不在说、笔尖呼不呼吸。
nonisolated struct RevealSource {
    let offset: Int
    let clock: RevealClock
    let speaking: Bool
    let breathes: Bool
}

/// 表格这类整块淡入的：淡完就停。
private struct FadingRun: View {
    let run: MarkdownText.Run
    let offset: Int
    let clock: RevealClock
    @State private var shownAt: Double?

    var body: some View {
        TimelineView(.animation(paused: shownAt == clock.settles)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let progress = clock.progress(offset, at: t) ?? 0
            RunView(run: run, fade: progress)
                .onChange(of: progress >= 1, initial: true) { _, done in if done { shownAt = clock.settles } }
        }
    }
}
