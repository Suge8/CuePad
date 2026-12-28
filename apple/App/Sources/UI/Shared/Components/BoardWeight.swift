import SwiftUI

extension TaskBoard.Column {
    var light: Bool { self == .todo || self == .done }

    func titleInk(_ palette: Palette) -> Color {
        switch self {
        case .todo: palette.ink2
        case .done: palette.ink3
        case .advancing, .waiting: palette.ink
        }
    }

    var titleWeight: Typography.Weight? { light ? .regular : nil }

    func countInk(_ palette: Palette) -> Color {
        switch self {
        case .advancing: palette.signature
        case .waiting: palette.waiting
        case .todo, .done: palette.ink3
        }
    }

    /// 要你定的那句最该一行读完，等你的最宽
    var share: CGFloat {
        switch self {
        case .waiting: 1.35
        case .advancing: 1.15
        case .todo, .done: 0.8
        }
    }
}
