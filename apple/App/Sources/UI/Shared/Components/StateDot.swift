import CueStore
import SwiftUI

extension SessionShown {
    func tint(_ palette: Palette) -> Color {
        switch status {
        case .asking: palette.waiting
        case .cueAsking: palette.ink
        case .delivery(.preparing), .delivery(.inTransit(.unconfirmed)): palette.ink3
        case .failed, .delivery(.failed): palette.failure
        case .working where quietSince != nil: palette.ink3
        case .working, .delivery: palette.signature
        case .unread, .awaitsReply: palette.replied
        case .idle, .resting, .fresh, .interrupted, .unknown, .offline, .ended: palette.ink3
        }
    }

    var isColored: Bool {
        switch status {
        case .delivery(.preparing), .delivery(.inTransit(.unconfirmed)): false
        case .asking, .awaitsReply, .failed, .working, .delivery, .unread: true
        case .cueAsking, .idle, .resting, .fresh, .ended, .interrupted, .unknown, .offline: false
        }
    }

    func labelTint(_ palette: Palette) -> Color {
        isColored || status == .cueAsking ? tint(palette) : status == .ended ? palette.ink3 : palette.ink2
    }

    func wash(_ palette: Palette) -> Color? {
        switch status {
        case .failed, .delivery(.failed): palette.failureWash
        case .unread, .awaitsReply: palette.repliedWash
        default: nil
        }
    }
}

/// 一条会话此刻的状态，全 App 只这一颗记号（小组件与灵动岛是同一画法的一帧，`DotStill`）。样子由 `DotLook` 定，颜色是 `tint`，同它旁边那个状态词。
struct StateDot: View {
    let shown: SessionShown
    /// 方框的边长，两点一格：10 是最小的一档，五格
    var side: CGFloat = 14
    var announces = false
    @Environment(\.palette) private var palette
    @ScaledMetric private var scale: CGFloat = 1

    private nonisolated static let midline = 0.36

    var body: some View {
        let box = side * scale
        let mark = DotLayer(look: shown.look, color: shown.tint(palette), plays: Motion.loops).frame(width: box, height: box)
        // 旁边是字时按第一行对齐（`.firstTextBaseline`）：小样没有基线，把它的中心放在那一行字的中线上。
        // 标的大小跟着旁边的字走，中线离基线约是字高的四成
        Group {
            // 只给读屏：每行一个悬停提示会让整页每行都挂一块跟踪区，滚动时跟着重算
            if announces { mark.iconLabel(shown.presence) } else { mark.readerHidden(true) }
        }
        .alignmentGuide(.firstTextBaseline) { [box] in $0[VerticalAlignment.center] + box * Self.midline }
    }
}
