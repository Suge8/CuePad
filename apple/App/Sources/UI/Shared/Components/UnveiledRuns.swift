#if os(macOS)
import SwiftUI

/// Mac 上看着它出来的一条：一块块往下露，还没出到的不排。出完了还是这一份，不换成平时的那份（`MarkdownText`）：换就要整条再排、再画一遍，屏上晚一帧。
struct UnveiledRuns: View {
    let runs: [MarkdownText.Run]
    let asked: AskedSpot?
    let reveal: Reveal
    let speaking: Bool
    @LoopsPlay private var play
    @State private var settledAt: Double?
    @State private var reached = 1

    var body: some View {
        let clock = reveal.clock, now = Date.now.timeIntervalSinceReferenceDate, still = clock.settles + (speaking ? Motion.Reveal.develop : RevealClock.linger)
        let starts = runs.reduce(into: [0]) { $0.append($0[$0.count - 1] + $1.length) }
        let due = runs.indices.prefix { clock.time(of: starts[$0]) <= now + Motion.Reveal.step }.count
        VStack(alignment: .leading, spacing: Spacing.item) {
            ForEach(0..<min(max(reached, due), runs.count), id: \.self) { index in
                if case .prose(let text) = runs[index] {
                    UnveiledProse(text: text, span: starts[index]..<starts[index + 1], reveal: reveal, speaking: speaking, play: play).askSpot(asked, in: runs, at: index)
                } else {
                    FadingRun(run: runs[index], offset: starts[index], clock: clock)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .preference(key: StillRevealing.self, value: settledAt != still && now < still)
        .task(id: still) {
            for index in runs.indices.dropFirst(due) {
                guard await Self.waits(until: clock.time(of: starts[index]) - Motion.Reveal.step) else { return }
                reached = index + 1
            }
            guard await Self.waits(until: still) else { return }
            settledAt = still
        }
    }

    private static func waits(until time: Double) async -> Bool {
        (try? await Task.sleep(for: .seconds(max(0, time - Date.now.timeIntervalSinceReferenceDate)))) != nil
    }
}

/// 一块正文从上往下揭开。字一到就排好、画好，之后不为出字再排、再画；每一帧只由时钟和排好的行算一遍，要改的都在这一遍里改完：
/// - 露多高（`Unveiled`）：隔 `Motion.Reveal.step` 长一次，一次长到下一次之前会出到的那一行。上面整栏对话只在这时跟着排。
/// - 定住的几行就是那份 `Text`，裁到最后一行定住的为止。
/// - 还在长的几行由上面几格画布照着 `Text` 排好的行画（`RevealPainter`）。
///
/// 行排在哪，由叠在同一处、只排不画的另一份报（`LineRecorder`），出完就撤。整段到的只有一份 `Text`，出着字也能跨段拖选；
/// 正在说的隔几段一份（`piece`）：来一小截只重排、重画最后那一份。一段一份的话视图太多，说到七千字时主线程错过的刷新多两倍。
///
/// 否决过的：
/// - 出到哪排到哪、显完的段换回普通的 `Text`：隔 0.1 秒那一次，占位、出字、画布在一帧里接连更新三四遍，要 26 毫秒，屏上三次里晚一次。
/// - 字自己分段画（`TextRenderer` 里只画定住的行）：整串画进一张贴图，高过 8192 点就一个字都没有。
/// - 照 `Text.LayoutKey` 报的位置：它按窗口记，每往上滑一步就把整段的行重报一遍。
private struct UnveiledProse: View {
    let text: AttributedString
    /// 它在整段话里从第几个字到第几个字（UTF-16）
    let span: Range<Int>
    let reveal: Reveal
    let speaking: Bool
    let play: LoopPlay
    @ScaledMetric(relativeTo: .body) private var lineSpacing = Typography.readingLineSpacing
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var scale
    @State private var rested: Rest?

    /// 正在说的攒够这么多字另起一份
    private static let piece = 600

    private struct Rest: Equatable {
        let settles: Double
        let breathing: Bool
    }

    var body: some View {
        let clock = reveal.clock, now = Date.now.timeIntervalSinceReferenceDate, rest = Rest(settles: clock.settles, breathing: speaking && play == .going)
        // 字都定住、笔尖也去了后面那块的，与早就出完、这会儿才重新摆出来的（离开又回来）：不再揭
        let passed = clock.developed(now) >= Double(span.upperBound) && clock.head(now) > Double(span.upperBound) + 1
        let growing = rested != rest && !passed && (speaking || now < clock.settles + RevealClock.linger)
        let pieces = Paragraphs.split(text, every: speaking ? Self.piece : .max)
        let words = column(pieces.count) { Text(pieces[$0].text).lineSpacing(lineSpacing).selectable() }
        let recorded = column(pieces.count, lines: reveal.lines) { index in
            let starts = pieces[index].starts.map { span.lowerBound + $0 }, end = index + 1 < pieces.count ? span.lowerBound + pieces[index + 1].starts[0] : span.upperBound
            Text(pieces[index].text).lineSpacing(lineSpacing)
                .textRenderer(LineRecorder(lines: reveal.lines, starts: starts, end: end))
                .layoutValue(key: RevealStart.self, value: starts[0])
        }
        let grounds = CodeGrounds(under: text, lineSpacing: lineSpacing)
        TimelineView(.animation(paused: !growing)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let veil = growing ? Veil(clock: clock, span: span, laid: reveal.lines.laid(in: span), at: t) : nil
            Unveiled(height: veil.map(\.height) ?? .infinity) {
                words.clipShape(Above(y: veil?.settledTo ?? .infinity))
                if growing { recorded.allowsHitTesting(false).readerHidden(true) }
            }
            .background(alignment: .topLeading) { grounds }
            .overlay(alignment: .topLeading) {
                if let veil {
                    let painter = RevealPainter(
                        frame: RevealFrame(clock: clock, t: t, speaking: speaking, breathes: play != .still), start: span.lowerBound, end: span.upperBound,
                        cell: Halftone.cell(scale: scale), hot: palette.thinkingHigh, warm: palette.thinkingMid)
                    ZStack(alignment: .topLeading) {
                        ForEach(RevealPainter.tiles(over: veil.growing, inked: veil.inked), id: \.self) { top in
                            Canvas { canvas, size in painter.draw(veil.growing, inked: veil.inked, from: top, on: canvas, size: size) }
                                .frame(height: RevealPainter.tile)
                                .offset(y: top)
                        }
                    }
                    .padding(-RevealPainter.bleed)
                    .allowsHitTesting(false)
                    .readerHidden(true)
                    .onChange(of: veil.settled && (!painter.penHere || speaking && !rest.breathing), initial: true) { _, done in if done { rested = rest } }
                }
            }
        }
    }

    private func column(_ pieces: Int, lines: RevealLines? = nil, @ViewBuilder piece: @escaping (Int) -> some View) -> some View {
        GroundedColumn(codes: [], spacing: lineSpacing, lines: lines) { ForEach(0..<pieces, id: \.self, content: piece) }
    }
}

/// 某一刻揭到哪
private struct Veil {
    /// 露多高。`nil`：还没排完，不知道各行在哪，先露一行
    let height: CGFloat?
    /// 定住的字到多低为止
    let settledTo: CGFloat
    /// 它之前的字都定住了
    let inked: Int
    /// 还在长的几行，前面带一行定住的：笔尖停在它末尾
    let growing: [RevealLine]
    /// 整块都定住了
    let settled: Bool

    init(clock: RevealClock, span: Range<Int>, laid: (lines: [RevealLine], whole: Bool), at t: Double) {
        let lines = laid.lines, head = clock.head(t), developed = clock.developed(t), step = Motion.Reveal.step
        let reach = clock.head((t / step).rounded(.down) * step + step)
        settled = developed >= Double(span.upperBound)
        guard let last = lines.last else {
            (height, settledTo, inked, growing) = (settled ? .infinity : nil, settled ? .infinity : 0, span.lowerBound, [])
            return
        }
        // 刚又来了一截、那一段还没重新排完的一两帧：最后一行还会变，不算定住
        let done = min(lines.prefix { Double($0.base + $0.high) <= developed }.count, laid.whole ? lines.count : lines.count - 1)
        let shown = max(1, lines.prefix { Double($0.base + $0.low) < reach }.count)
        height = shown < lines.count ? lines[shown - 1].rect.maxY : laid.whole ? .infinity : last.rect.maxY
        settledTo = done == lines.count ? last.rect.maxY + RevealPainter.bleed : done == 0 ? 0 : (lines[done - 1].rect.maxY + lines[done].rect.minY) / 2
        inked = done == 0 ? span.lowerBound : lines[done - 1].end
        growing = Array(lines[max(0, done - 1)...].prefix { Double($0.base + $0.low) < head })
    }
}

/// 第 `y` 点以上，左右和顶上多留一圈：伸出框外的笔画不裁。`.infinity`：不裁，给无限大的范围系统就不挂裁剪那一层（macOS 27 实测）。
/// 给刚好盖住的范围的话，看着出来的每条话出完了还各留一层，流得越久越多，画面一动系统就逐层过一遍。
nonisolated private struct Above: Shape {
    let y: CGFloat

    func path(in rect: CGRect) -> Path {
        let bleed = RevealPainter.bleed
        return y == .infinity ? Path(.infinite) : Path(CGRect(x: rect.minX - bleed, y: rect.minY - bleed, width: rect.width + 2 * bleed, height: y + bleed))
    }
}

/// 字照整块排，只占露出来的那么高；叠着的几份照同一个宽来排，大小随头一份。
private struct Unveiled: Layout {
    /// `nil`：头一行那么高
    let height: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews[0].dimensions(in: whole(proposal))
        return CGSize(width: size.width, height: min(size.height, height ?? size[.firstTextBaseline] + size.height - size[.lastTextBaseline]))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews { view.place(at: bounds.origin, proposal: whole(proposal)) }
    }

    private func whole(_ proposal: ProposedViewSize) -> ProposedViewSize { ProposedViewSize(width: proposal.width, height: nil) }
}

/// 只排不画：把系统排好的行记给逐帧画的那一层（`RevealLines`）。
nonisolated private struct LineRecorder: TextRenderer {
    let lines: RevealLines
    /// 里面各段从整段话的第几个字起，与最后一段到哪
    let starts: [Int]
    let end: Int

    func draw(layout: Text.Layout, in context: inout GraphicsContext) { lines.store(layout, starts: starts, end: end) }
}
#endif
