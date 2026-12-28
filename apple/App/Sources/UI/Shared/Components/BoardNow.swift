import CueStore
import SwiftUI

struct BoardNow: View {
    let pulse: BoardPulse
    let said: String?
    var lines = 2
    @Environment(\.palette) private var palette

    var body: some View {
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
                line.foregroundStyle(pulse.tier == .resting ? palette.ink3 : palette.ink2)
                    .overlay { if Motion.loops, pulse.isRunning { LoopLayer(kind: .sheen, color: palette.signature).mask { line }.allowsHitTesting(false) } }
            }
        }
        .font(TaskMetrics.caption)
        .lineLimit(lines)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentTransition(.opacity)
        .animation(Motion.fade, value: said)
        .readerHidden(true)
    }

    /// 在跑时图标与卡沿的流光已经说了在跑，只写做到哪了。
    private var sentence: AttributedString {
        guard let shown = pulse.shown, !shown.isOffline, pulse.speaks || !pulse.isRunning || said == nil else { return AttributedString(said ?? "") }
        return shown.sentence(said, tint: pulse.tint(palette))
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

struct BoardWord: View {
    let pulse: BoardPulse
    /// 挨着名字时常规字重，平时的不带色，不抢名字
    var beside = false
    @Environment(\.palette) private var palette

    var body: some View {
        if case .context(let meter) = pulse.word {
            ContextFact(meter: meter).gaugeSeat()
        } else if let shown = pulse.shown, !shown.isOffline {
            Text(shown.label).emphasis(beside ? nil : .bold).foregroundStyle(beside && !pulse.speaks ? palette.ink3 : pulse.tint(palette))
                .transition(.asymmetric(insertion: .opacity, removal: .opacity.animation(Motion.yield)))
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
                    Text(meter.percent).foregroundStyle(tint).counting(meter.used)
                }
                .gaugeSeat()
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

extension EnvironmentValues {
    @Entry var gaugeCard: Namespace.ID?
}

private extension View {
    func gaugeSeat() -> some View { modifier(GaugeSeat()) }
}

/// 一张卡里上下文只有一个读数：快满时它从底下那一行走到标题底下，不是这里没了、那里冒出来
private struct GaugeSeat: ViewModifier {
    @Environment(\.gaugeCard) private var card

    func body(content: Content) -> some View {
        if let card {
            content.matchedGeometryEffect(id: "gauge", in: card, properties: .position)
                .transition(.asymmetric(insertion: Motion.pop, removal: .opacity.animation(Motion.yield)))
        } else {
            content
        }
    }
}
