import CueStore
import SwiftUI

struct BoardNow: View {
    let pulse: BoardPulse
    let said: String?
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
            if let shown = pulse.shown { StateDot(shown: shown) }
            if let handoff = pulse.handoff {
                BoardWord(pulse: pulse).layoutPriority(1)
                HandoffLine(handoff: handoff).foregroundStyle(palette.ink2)
            } else {
                BoardSentence(pulse: pulse, said: said, bold: TaskMetrics.captionBold)
            }
        }
        .font(TaskMetrics.caption)
        .lineLimit(2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .readerHidden(true)
    }
}

/// 此刻做到哪了的那一句，字号由外面给（状态字的粗体 `bold` 同一档）。在跑时网点已经说了在跑，不再写状态字；要你管的、停着的，状态字在前，连成一段一起换行。
struct BoardSentence: View {
    let pulse: BoardPulse
    let said: String?
    let bold: Font
    @Environment(\.palette) private var palette

    var body: some View {
        let line = Text(text)
        line.foregroundStyle(pulse.tier == .resting ? palette.ink3 : palette.ink2)
            .overlay { if Motion.loops, pulse.isRunning { LoopLayer(kind: .sheen, color: palette.signature).mask { line }.allowsHitTesting(false) } }
            .contentTransition(.opacity)
            .animation(Motion.fade, value: said)
    }

    private var text: AttributedString {
        guard let shown = pulse.shown, !shown.isOffline, pulse.speaks || !pulse.isRunning || said == nil else { return AttributedString(Widow.joined(said ?? "")) }
        return shown.sentence(said, tint: pulse.tint(palette), bold: bold)
    }
}

extension SessionShown {
    /// 状态字后面接着那一句。
    @MainActor func sentence(_ said: String?, tint: Color, bold: Font) -> AttributedString {
        var word = AttributedString(label)
        word.font = bold
        word.foregroundColor = tint
        return said.map { word + AttributedString("  " + Widow.joined($0)) } ?? word
    }
}

struct BoardWord: View {
    let pulse: BoardPulse
    @Environment(\.palette) private var palette

    var body: some View {
        if let shown = pulse.shown, !shown.isOffline {
            Text(shown.label).emphasis(.bold).foregroundStyle(pulse.tint(palette))
        }
    }
}

struct BoardVitals: View {
    let pulse: BoardPulse
    @Environment(\.palette) private var palette

    private static let ring: CGFloat = 10
    private static let stroke: CGFloat = 2

    private var meter: ContextMeter? {
        pulse.session?.context.flatMap(ContextMeter.init).flatMap { $0.level == .roomy ? nil : $0 }
    }

    var body: some View {
        HStack(spacing: Spacing.item) {
            if let meter {
                // 会自己压缩的用满了也没有事，不亮色
                let tint = meter.compactsAt == nil ? meter.level.ink(palette) : palette.ink3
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
