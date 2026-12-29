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
                } else {
                    let line = Text(sentence).frame(maxWidth: .infinity, alignment: .leading)
                    let ink = pulse.tier == .resting ? palette.ink3 : leads ? palette.ink : palette.ink2
                    if Motion.loops, pulse.isRunning, said != nil {
                        // 墨与光一起从字形里透出来：光盖在画好的字上时，字边叠两遍，流到哪哪就粗一圈，看着像抖
                        line.hidden().overlay { ZStack { ink; LoopLayer(kind: .glide, color: palette.glide) }.mask { line }.allowsHitTesting(false) }
                    } else {
                        line.foregroundStyle(ink)
                    }
                }
            }
        }
        .font(font)
        .lineLimit(lines)
        .frame(maxWidth: .infinity, alignment: .leading)
        .readerHidden(true)
    }

    private var font: Font { leads ? Typography.doing : TaskMetrics.caption }
    private var bold: Font { leads ? Typography.doingBold : TaskMetrics.captionBold }

    private enum Shows: Hashable { case handoff, sentence(AttributedString) }

    private var shows: Shows { pulse.handoff != nil ? .handoff : .sentence(sentence) }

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

/// 此刻的状态字
struct BoardWord: View {
    let pulse: BoardPulse
    /// 挨着名字的：常规字重，平时的不带色，不抢名字
    var beside = false
    var alignment = Alignment.leadingFirstTextBaseline
    @Environment(\.palette) private var palette

    private var shows: String? {
        pulse.shown.flatMap { $0.isOffline ? nil : $0.label }
    }

    var body: some View {
        TurnCell(shows: shows, alignment: alignment) {
            if let shown = pulse.shown {
                Text(shown.label).emphasis(beside ? nil : .bold).foregroundStyle(beside && !pulse.speaks ? palette.ink3 : pulse.tint(palette))
            }
        }
    }
}

/// 行尾的上下文读数：没有时不占地方，有时旁边的字让它，不另起一行。
struct BoardMeter: View {
    let meter: ContextMeter?
    /// 与旁边那样隔开的一边
    let gap: Edge.Set

    var body: some View {
        TurnCell(shows: meter == nil ? nil : true, alignment: .trailingFirstTextBaseline) {
            if let meter { ContextFact(meter: meter).padding(gap, Spacing.item) }
        }
        .lineLimit(1).fixedSize()
    }
}

struct BoardVitals: View {
    let pulse: BoardPulse

    private var meter: ContextMeter? {
        pulse.session?.context.flatMap(ContextMeter.init).flatMap { $0.level == .roomy ? nil : $0 }
    }

    var body: some View {
        HStack(spacing: 0) {
            BoardMeter(meter: meter, gap: .trailing)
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
