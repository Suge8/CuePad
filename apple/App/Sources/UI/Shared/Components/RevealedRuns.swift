import SwiftUI

/// 出字中的一条：跟着显示刷新逐帧画，显完（正在说的那句等下一截时笔尖呼吸，不呼吸的话也一样）就停。
/// 逐帧画的那一层盖在一份不出字、排到同一处（`Extent`）的占位上：SwiftUI 里逐帧换内容的视图会让它上面每一层重新量尺寸，
/// 直到整栏对话（三个会话流式输出时主线程四成花在这里）；盖在上面的那一层不参与量尺寸，占位只在来字、出到新的一块或新的一段时才变。
struct RevealedRuns: View {
    let runs: [MarkdownText.Run]
    let clock: RevealClock
    let speaking: Bool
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
            TimelineView(.animation(paused: settledAt == still && !(speaking && breathes))) { context in
                let frame = RevealFrame(clock: clock, t: context.date.timeIntervalSinceReferenceDate, pen: pen(at: context.date.timeIntervalSinceReferenceDate))
                VStack(alignment: .leading, spacing: Spacing.item) {
                    ForEach(Array(offsets.enumerated()), id: \.offset) { index, offset in
                        if Double(offset) < frame.head { RunView(run: runs[index], reveal: (frame, offset)) }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: self.extent(offsets, head: frame.head), initial: true) { _, now in reached = now }
            }
        }
        .task(id: still) {
            guard (try? await Task.sleep(for: .seconds(max(0, still - Date.now.timeIntervalSinceReferenceDate)))) != nil else { return }
            settledAt = still
        }
    }

    private func extent(_ offsets: [Int], head: Double) -> Extent {
        let shown = offsets.prefix { Double($0) < head }.count
        guard shown > 0, case .prose(let text) = runs[shown - 1] else { return Extent(runs: shown) }
        return Extent(runs: shown, paragraphs: Paragraphs.shown(text, from: offsets[shown - 1], head: head))
    }

    private func pen(at t: Double) -> Double {
        guard clock.head(t) >= Double(clock.length) else { return 1 }
        if speaking { return breathes ? 0.55 + 0.45 * cos((t - clock.settles) * 4.2) : 1 }
        return max(0, 1 - (t - clock.settles) / Motion.Reveal.penFade)
    }

    private static func offsets(_ runs: [MarkdownText.Run]) -> [Int] {
        var at = 0
        return runs.map { run in
            defer { at += run.length }
            return at
        }
    }
}
