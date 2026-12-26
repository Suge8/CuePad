import SwiftUI

struct ContextBoundary: View {
    let id: UUID
    let title: String
    @Environment(\.palette) private var palette

    var body: some View {
        ChatMarker(id: id, ruled: true, action: nil) {
            HStack(spacing: Spacing.glyph) {
                Image(.renew).imageScale(.small)
                Text(title).foregroundStyle(palette.ink2)
            }
        }
    }
}
