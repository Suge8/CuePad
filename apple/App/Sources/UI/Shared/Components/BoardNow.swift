import CueStore
import SwiftUI

struct BoardNow: View {
    let pulse: BoardPulse
    let said: String?
    var lines = 2
    /// 进行中的卡与行上它是最要紧的一句，比名字大、比名字深
    var leads = false
    /// 先放着的那几件：只写那一句，状态不着色
    var calm = false
    @Environment(\.palette) private var palette

    var body: some View {
        TurnCell(shows: shows) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
                if let handoff = pulse.handoff {
                    BoardWord(pulse: pulse).layoutPriority(1)
                    HandoffLine(handoff: handoff).foregroundStyle(palette.ink2)
                } else {
                    let line = Text(sentence).frame(maxWidth: .infinity, alignment: .leading)
                    let ink = pulse.tier == .resting && pulse.shown?.still != true ? palette.ink3 : leads && !calm ? palette.ink : palette.ink2
                    if Motion.loops, pulse.isRunning, !pulse.speaks {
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

    /// 在跑时图标与卡沿的流光已经说了在跑，只写做到哪了；还没说到做到哪的写此刻的状态，同一种字：粗体带色只给要他留意的，平常的状态不比一句真进展抢眼。
    private var sentence: AttributedString {
        guard let shown = pulse.shown else { return AttributedString(said ?? "") }
        if calm { return AttributedString(said ?? shown.label) }
        // 那台离线了：停在最后做的那一步，不在每一行再说一遍离线
        if shown.away != nil, shown.status == .unknown, let session = pulse.session { return AttributedString(said ?? SessionShown(state: session.state).label) }
        if !pulse.speaks, pulse.isRunning || shown.halt != nil || said == nil { return AttributedString(said ?? shown.label) }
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
    var alignment = Alignment.leadingFirstTextBaseline
    @Environment(\.palette) private var palette

    private var shows: String? {
        pulse.shown.flatMap { $0.isQuiet && $0.away != nil ? nil : $0.label }
    }

    var body: some View {
        TurnCell(shows: shows, alignment: alignment) {
            if let shown = pulse.shown {
                Text(shown.label).emphasis(.bold).foregroundStyle(pulse.tint(palette))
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
    /// 同排写着哪个项目
    let project: Project?

    var body: some View {
        HStack(spacing: 0) {
            BoardMeter(meter: pulse.fullContext, gap: .trailing)
            if let resumes = pulse.shown?.resumes { Text(verbatim: resumes) } else if let clock = pulse.clock(beside: project) { TimeSpent(clock: clock) }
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
