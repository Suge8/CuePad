import CueStore
import SwiftUI

extension SessionShown {
    func tint(_ palette: Palette) -> Color {
        switch status {
        case .asking: palette.waiting
        case .cueAsking: palette.ink
        case .delivery(.preparing), .delivery(.inTransit(.unconfirmed)): palette.ink3
        case .failed, .delivery(.failed): palette.failure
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
