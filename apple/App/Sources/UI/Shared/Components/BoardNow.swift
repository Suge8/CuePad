import CueStore
import SwiftUI

struct BoardNow: View {
    let pulse: BoardPulse
    let said: String?
    /// 前面画不画状态记号：总览里它在名字那一行（`BoardLine`）
    var marked = true
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
            if marked, let shown = pulse.shown { StateDot(shown: shown) }
            if let handoff = pulse.handoff {
                BoardWord(pulse: pulse).layoutPriority(1)
                HandoffLine(handoff: handoff).foregroundStyle(palette.ink2)
            } else if case .context = pulse.word {
                let word = BoardWord(pulse: pulse).fixedSize(), line = said.map { Text(verbatim: $0).foregroundStyle(palette.ink2) }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.item) { word; line }
                    VStack(alignment: .leading, spacing: Spacing.hair) { word; line }
                }
                .lineLimit(1)
            } else {
                let line = Text(sentence)
                line.foregroundStyle(pulse.tier == .resting ? palette.ink3 : palette.ink2)
                    .overlay { if Motion.loops, pulse.isRunning { LoopLayer(kind: .sheen, color: palette.signature).mask { line }.allowsHitTesting(false) } }
            }
        }
        .font(TaskMetrics.caption)
        .lineLimit(marked ? 2 : 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentTransition(.opacity)
        .animation(Motion.fade, value: said)
        .readerHidden(true)
    }

    /// 在跑时网点与卡沿的流光已经说了在跑，只写做到哪了。
    private var sentence: AttributedString {
        guard let shown = pulse.shown, !shown.isOffline, pulse.speaks || !pulse.isRunning || said == nil else { return AttributedString(said ?? "") }
        return shown.sentence(said, tint: pulse.tint(palette))
    }
}

extension SessionShown {
    /// 状态字后面接着那一句，连成一段一起换行。
    @MainActor func sentence(_ said: String?, tint: Color) -> AttributedString {
        var word = AttributedString(label)
        word.font = TaskMetrics.captionBold
        word.foregroundColor = tint
        return said.map { word + AttributedString("  " + $0) } ?? word
    }
}

struct BoardWord: View {
    let pulse: BoardPulse
    /// 挨着名字时常规字重，平时的不带色，不抢名字
    var beside = false
    @Environment(\.palette) private var palette

    var body: some View {
        if case .context(let meter) = pulse.word {
            ContextFact(meter: meter)
        } else if let shown = pulse.shown, !shown.isOffline {
            Text(shown.label).emphasis(beside ? nil : .bold).foregroundStyle(beside && !pulse.speaks ? palette.ink3 : pulse.tint(palette))
        }
    }
}

struct BoardVitals: View {
    let pulse: BoardPulse
    @Environment(\.palette) private var palette

    private static let ring: CGFloat = 10
    private static let stroke: CGFloat = 2

    private var meter: ContextMeter? {
        if case .context = pulse.word { return nil }
        return pulse.session?.context.flatMap(ContextMeter.init).flatMap { $0.level == .roomy ? nil : $0 }
    }

    var body: some View {
        HStack(spacing: Spacing.item) {
            if let meter {
                let tint = meter.level.ink(palette)
                HStack(spacing: Spacing.tight) {
                    Circle().stroke(palette.track, lineWidth: Self.stroke)
                        .overlay { Circle().trim(from: 0, to: meter.fraction).stroke(tint, style: StrokeStyle(lineWidth: Self.stroke, lineCap: .round)).rotationEffect(.degrees(-90)) }
                        .frame(width: Self.ring, height: Self.ring)
                    Text(meter.percent).foregroundStyle(tint)
                }
                .help(meter.help.visible)
            }
            if let clock = pulse.shown?.clock { TimeSpent(clock: clock) }
        }
        .fixedSize()
    }
}

struct TimeSpent: View {
    let clock: SessionClock
    @Environment(\.palette) private var palette

    var body: some View {
        LiveText(style: clock.live(.span)) { [ink = palette.ink3] text in Text(text).foregroundStyle(ink) }
    }
}
