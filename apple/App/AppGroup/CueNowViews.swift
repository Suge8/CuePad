import SwiftUI

extension AnyTransition {
    static let handOff = AnyTransition.asymmetric(
        insertion: .opacity.animation(Motion.fade.delay(Motion.Fade.yield)), removal: .opacity.animation(Motion.yield))
}

/// App 与小组件同一份：等你的与工作中的各几件（`CueNow.counts`），没有就不占地方。
struct CueLedger: View {
    let now: CueNow
    @Environment(\.palette) private var palette

    var body: some View {
        let counts = now.counts
        if !counts.isEmpty {
            Text(line(counts))
                .monospacedDigit()
                .foregroundStyle(palette.ink2)
                .contentTransition(.numericText())
                .animation(Motion.fade, value: counts)
                .transition(.opacity)
                .accessibilityLabel(Dotted(counts.map(\.words)).spoken)
        }
    }

    private func line(_ counts: [CueNow.Entry]) -> AttributedString {
        counts.enumerated().reduce(into: AttributedString()) { line, next in
            if next.offset > 0 { line += AttributedString(Dotted.separator) }
            line += next.element.line(number: next.element.tone.color(palette))
        }
    }
}

extension CueNow.Entry {
    /// 数接词（"3 等你"）：每种一个整句的键，英文的语序在目录里；数加粗、着 `number` 色，词随外面。
    /// 数以整数进键（"%lld 等你"），不以 `Text` 插进去：后者的键是"%@ 等你"，与别处同字的句子撞成一条、只能有一种英文。
    func line(number: Color) -> AttributedString {
        var line = AttributedString(words)
        if let digits = line.range(of: String(count)) {
            line[digits].foregroundColor = number
            line[digits].inlinePresentationIntent = .stronglyEmphasized
        }
        return line
    }

    var words: String {
        switch kind {
        case .waiting: String(localized: "\(count) 等你")
        case .working: String(localized: "\(count) 工作中")
        case .unconfirmed: String(localized: "\(count) 状态未确认")
        }
    }
}

extension CueNow.Tone {
    func color(_ palette: Palette) -> Color {
        switch self {
        case .moving: palette.signature
        case .asks: palette.waiting
        case .reply, .done: palette.replied
        case .failed: palette.failure
        case .quiet: palette.ink3
        }
    }
}

