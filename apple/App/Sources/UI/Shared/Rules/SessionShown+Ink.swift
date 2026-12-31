import CueStore
import SwiftUI

extension SessionShown {
    func tint(_ palette: Palette) -> Color {
        guard !still else { return palette.ink3 }
        return switch status {
        case .asking: palette.waiting
        case .cueAsking: palette.ink
        case .delivery(.preparing), .delivery(.inTransit(.unconfirmed)): palette.ink3
        case .failed, .delivery(.failed): palette.failure
        case .working, .delivery: palette.signature
        case .unread, .awaitsReply: palette.replied
        case .halted, .idle, .resting, .fresh, .interrupted, .unknown, .ended: palette.ink3
        }
    }

    var isColored: Bool {
        guard !still else { return false }
        return switch status {
        case .delivery(.preparing), .delivery(.inTransit(.unconfirmed)): false
        case .asking, .awaitsReply, .failed, .working, .delivery, .unread: true
        case .halted, .cueAsking, .idle, .resting, .fresh, .ended, .interrupted, .unknown: false
        }
    }

    func labelTint(_ palette: Palette) -> Color {
        isColored || status == .cueAsking ? tint(palette) : status == .ended ? palette.ink3 : palette.ink2
    }

    func wash(_ palette: Palette) -> Color? {
        guard !still else { return nil }
        return switch status {
        case .failed, .delivery(.failed): palette.failureWash
        case .unread, .awaitsReply: palette.repliedWash
        default: nil
        }
    }
}
