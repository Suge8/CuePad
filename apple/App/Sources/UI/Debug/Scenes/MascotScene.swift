#if DEBUG
import SwiftUI

/// 空态插图的验收台：mascots 七幅按空态里的实际大小（104pt）一排，下面放大到 192pt 两排
extension DebugSceneEntry {
    static let mascots = DebugSceneEntry("mascots", overlay: { _ in
        #if os(macOS)
        AnyView(MascotSheet().withPalette())
        #else
        AnyView(MascotSheet())
        #endif
    })
}

private struct MascotSheet: View {
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 40) {
            row(Mascot.allCases, side: 104)
            row(Array(Mascot.allCases.prefix(4)), side: 192)
            row(Array(Mascot.allCases.suffix(3)), side: 192)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.paper)
    }

    private func row(_ mascots: [Mascot], side: CGFloat) -> some View {
        HStack(spacing: 32) {
            ForEach(mascots, id: \.self) { mascot in
                VStack(spacing: 6) {
                    MascotArt(mascot).frame(width: side, height: side)
                    Text(verbatim: "\(mascot)").font(.system(size: 11).monospaced()).foregroundStyle(palette.ink3)
                }
            }
        }
    }
}
#endif
