import SwiftUI

/// 挨着一句话的图标钮：垫一颗淡底的圆，才和句子前面那个只表示状态的图形分得开。
/// 撤销、重试这类转圈的图形，指上去朝要转的方向偏一点（`Motion.Spin`）。
struct DiscButton: View {
    let title: String
    let icon: Icon
    /// 点了、结果还没回来：原地转一圈
    var spins = false
    /// 撤销的箭头点了就离开钮，成了结果那一句前面的图形（`undoArrow`）
    var travels: Namespace.ID?
    let action: () -> Void

    /// 钮在一颗这么高的胶囊尾上时离右边多远：圆的上下与右边一样宽。
    static func inset(in height: CGFloat) -> CGFloat { (height - max(ControlSize.inline.height, ControlSize.target)) / 2 }

    var body: some View {
        Button(action: action) {
            Label { Text(verbatim: title) } icon: { SpinGlyph(icon: icon, spins: spins).undoArrow(in: travels) }.labelStyle(.iconOnly)
        }
        .buttonStyle(ControlButtonStyle(kind: .round, size: .inline))
        .help(title)
    }
}

extension View {
    @ViewBuilder func undoArrow(in space: Namespace.ID?) -> some View {
        if let space { matchedGeometryEffect(id: Icon.undo, in: space) } else { self }
    }
}

private struct SpinGlyph: View {
    let icon: Icon
    let spins: Bool
    @Environment(\.buttonHovered) private var hovered

    var body: some View {
        Image(icon)
            .rotationEffect(.degrees(icon.spin * (spins ? 360 : hovered ? Motion.Spin.lean : 0)))
            .animation(Motion.travel, value: spins)
            .animation(Motion.nudge, value: hovered)
    }
}

private extension Icon {
    var spin: Double {
        switch self {
        case .undo, .restore: -1
        case .retry, .renew: 1
        default: 0
        }
    }
}
