import CueStore
import SwiftUI

struct BoardNow: View {
    let pulse: BoardPulse
    let said: String?
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if let shown = pulse.shown { StateDot(shown: shown).padding(.trailing, Spacing.tight) }
            BoardWord(pulse: pulse, gap: Spacing.tight).layoutPriority(1)
            TurnCell(shows: pulse.handoff == nil ? said : "") { line }
        }
        .font(TaskMetrics.caption)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .readerHidden(true)
    }

    @ViewBuilder private var line: some View {
        if let handoff = pulse.handoff {
            HandoffLine(handoff: handoff).foregroundStyle(palette.ink2)
        } else if let said {
            let line = Text(verbatim: said)
            line.foregroundStyle(pulse.tier == .resting ? palette.ink3 : palette.ink2)
                .overlay { if Motion.loops, pulse.isRunning { LoopLayer(kind: .sheen, color: palette.signature).mask { line }.allowsHitTesting(false) } }
        }
    }
}

/// 此刻的状态字；上下文快满时换成读数
struct BoardWord: View {
    let pulse: BoardPulse
    /// 挨着名字的：常规字重，平时的不带色，不抢名字
    var beside = false
    var gap: CGFloat = 0
    var alignment = Alignment.leadingFirstTextBaseline
    @Environment(\.palette) private var palette

    private var shows: String? {
        if case .context = pulse.word { return "" }
        return pulse.shown.flatMap { $0.isOffline ? nil : $0.label }
    }

    var body: some View {
        TurnCell(shows: shows, alignment: alignment) {
            Group {
                if case .context(let meter) = pulse.word {
                    ContextFact(meter: meter)
                } else if let shown = pulse.shown {
                    Text(shown.label).emphasis(beside ? nil : .bold).foregroundStyle(beside && !pulse.speaks ? palette.ink3 : pulse.tint(palette))
                }
            }
            .padding(.trailing, gap)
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
        HStack(spacing: 0) {
            TurnCell(shows: meter == nil ? nil : true, alignment: .trailing) { if let meter { gauge(meter).padding(.trailing, Spacing.item) } }
            if let clock = pulse.shown?.clock { TimeSpent(clock: clock) }
        }
        .fixedSize()
    }

    private func gauge(_ meter: ContextMeter) -> some View {
        let tint = meter.level.ink(palette)
        return HStack(spacing: Spacing.tight) {
            Circle().stroke(palette.track, lineWidth: Self.stroke)
                .overlay { Circle().trim(from: 0, to: meter.fraction).stroke(tint, style: StrokeStyle(lineWidth: Self.stroke, lineCap: .round)).rotationEffect(.degrees(-90)) }
                .frame(width: Self.ring, height: Self.ring)
            Text(meter.percent).foregroundStyle(tint).counting(meter.used)
        }
        .help(meter.help.visible)
    }
}

struct TimeSpent: View {
    let clock: SessionClock
    @Environment(\.palette) private var palette

    var body: some View {
        LiveText(style: clock.live(.span)) { [ink = palette.ink3] text in Text(text).foregroundStyle(ink) }
    }
}
