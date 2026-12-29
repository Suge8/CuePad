import CueStore
import SwiftUI

struct BoardNow: View {
    let pulse: BoardPulse
    let said: String?
    var lines = 2
    /// 进行中的卡与行上它是最要紧的一句，比名字大、比名字深
    var leads = false
    @Environment(\.palette) private var palette

    var body: some View {
        TurnCell(shows: shows) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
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
                    line.foregroundStyle(pulse.tier == .resting ? palette.ink3 : leads ? palette.ink : palette.ink2)
                        .overlay { if Motion.loops, pulse.isRunning { LoopLayer(kind: .sheen, color: palette.signature).mask { line }.allowsHitTesting(false) } }
                }
            }
        }
        .font(font)
        .lineLimit(lines)
        .frame(maxWidth: .infinity, alignment: .leading)
        .readerHidden(true)
    }

    private var font: Font { leads ? Typography.body : TaskMetrics.caption }
    private var bold: Font { leads ? Typography.bodyBold : TaskMetrics.captionBold }

    private enum Shows: Hashable { case handoff, meter(String?), sentence(AttributedString) }

    /// 换了哪一样才算换内容；读数自己跳的不算
    private var shows: Shows {
        if pulse.handoff != nil { return .handoff }
        if case .context = pulse.word { return .meter(said) }
        return .sentence(sentence)
    }

    /// 在跑时图标与卡沿的流光已经说了在跑，只写做到哪了。
    private var sentence: AttributedString {
        guard let shown = pulse.shown, !shown.isOffline, pulse.speaks || !pulse.isRunning || said == nil else { return AttributedString(said ?? "") }
        return shown.sentence(said, tint: pulse.tint(palette), bold: bold)
    }
}

extension SessionShown {
    /// 状态字后面接着那一句，连成一段一起换行。
    @MainActor func sentence(_ said: String?, tint: Color, bold: Font = TaskMetrics.captionBold) -> AttributedString {
        var word = AttributedString(label)
        word.font = bold
        word.foregroundColor = tint
        return said.map { word + AttributedString("  " + $0) } ?? word
    }
}

/// 此刻的状态字；上下文快满时换成读数
struct BoardWord: View {
    let pulse: BoardPulse
    /// 挨着名字的：常规字重，平时的不带色，不抢名字
    var beside = false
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
