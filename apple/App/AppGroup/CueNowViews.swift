import SwiftUI

extension AnyTransition {
    static let handOff = AnyTransition.asymmetric(
        insertion: .opacity.animation(Motion.fade.delay(Motion.Fade.yield)), removal: .opacity.animation(Motion.yield))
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

