import SwiftUI

/// 会话条放不下时从左边拉出来、盖在纸上的那一份：底下垫着窗口左边那一块糊开的天（`SkyHaze`），看着就是平时压在天上的那一条。
struct RailDrawer<Rail: View>: View {
    let open: Bool
    let haze: CGImage?
    /// 窗口多宽
    let window: CGFloat
    let close: () -> Void
    @ViewBuilder let rail: Rail
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack(alignment: .leading) {
            if open { DrawerCatcher(close: close).transition(.identity) }
            rail
                .frame(maxHeight: .infinity)
                .background {
                    GeometryReader { room in SkyHaze(image: haze, window: CGSize(width: window, height: room.size.height)) }
                        .clipped()
                        // 影子只挂在底那块上：挂在整块内容上要先离屏合成里面的字再糊影子（同 `PaperSurface`）
                        .background { palette.sidebar.elevation(.panel) }
                        .ignoresSafeArea()
                }
                .pageActive(open)
                .modifier(DrawerSlide(open: open))
                .readerHidden(!open)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
