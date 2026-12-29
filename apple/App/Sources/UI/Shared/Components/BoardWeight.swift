import SwiftUI

extension TaskBoard.Column {
    var light: Bool { self == .todo || self == .done }

    func countInk(_ palette: Palette) -> Color {
        switch self {
        case .advancing: palette.signature
        case .waiting: palette.waiting
        case .todo, .done: palette.ink3
        }
    }
}
