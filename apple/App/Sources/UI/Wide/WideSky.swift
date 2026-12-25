import CoreImage
import SwiftUI

/// 整个宽屏窗口底下的一片天：各块是浮在它上面的纸，会话条与 Cue 直接待在天上，没有自己的板。
/// 会话条那一列的天是糊开、蒙一层薄雾的（`SkyHaze`，同手机的侧栏）：一行行小字压在清晰的网点上读不出来（做成画面比过）。
/// 雾往右淡进清的天，淡的那一截在纸底下；iPad 顶上状态栏那一条也蒙着，状态栏的字不分左右都读得出。
struct WideSky: View {
    let sizes: WideMetrics
    /// 状态栏占的那一截，纸从它下面起
    let head: CGFloat
    @Binding var haze: CGImage?
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    private static let fade: CGFloat = 160
    private static let headFade: CGFloat = 40

    var body: some View {
        GeometryReader { room in
            let window = room.size
            ZStack(alignment: .topLeading) {
                WindowSky(window: window) { sky in
                    Task {
                        haze = await SkyHaze.draw(sky)
                        CueOpening.shared.drewSky()
                    }
                }
                SkyHaze(image: haze, window: window).mask(alignment: .topLeading) { veiled }
                #if os(iOS)
                // 状态栏的字一半压在会话条的雾上、一半压在清的天上，系统只给一种颜色：这一条再蒙一层，两头都够浅（深色外观都够深）
                LinearGradient(colors: [palette.skyVeil, .clear], startPoint: .init(x: 0.5, y: head / (head + Self.headFade)), endPoint: .bottom).frame(height: head + Self.headFade)
                #endif
                if workspace.cue.beat == .away { palette.backdrop }
                ForEach(sizes.widths.indices, id: \.self) { index in
                    SheetShade()
                        .frame(width: sizes.width(index), height: max(0, window.height - head - 2 * sizes.margin))
                        .offset(x: sizes.origin(index, window: sizes.window), y: head + sizes.margin)
                }
            }
            .frame(width: window.width, height: window.height, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .readerHidden(true)
    }

    private var veiled: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(stops: [.init(color: .black, location: Chrome.rail / (Chrome.rail + Self.fade)), .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing)
                .frame(width: Chrome.rail + Self.fade)
            #if os(iOS)
            LinearGradient(stops: [.init(color: .black, location: head / (head + Self.headFade)), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
                .frame(height: head + Self.headFade)
            #endif
        }
    }
}

/// 纸投在天上的影子：一张九宫格的小图拉开，只有外面一圈、中间是空的。挂真的模糊阴影，纸里哪儿一动，那一大片都要重新糊一遍。
/// 纸滑动时它不跟着动，当场在终点：只有一圈，纸滑到了才看得出。
private struct SheetShade: View {
    @Environment(\.palette) private var palette

    private static let light = draw(Palette(dark: false)), dark = draw(Palette(dark: true))
    private static let scale: CGFloat = 2
    private static var cap: CGFloat { Elevation.panel.reach + Radius.sheet }

    var body: some View {
        Image(decorative: palette.dark ? Self.dark : Self.light, scale: Self.scale)
            .resizable(capInsets: EdgeInsets(top: Self.cap, leading: Self.cap, bottom: Self.cap, trailing: Self.cap))
            .padding(-Elevation.panel.reach)
    }

    private static func draw(_ palette: Palette) -> CGImage {
        let sheet = RoundedRectangle(cornerRadius: Radius.sheet)
        let renderer = ImageRenderer(content: sheet.fill(.black).elevation(.panel)
            .overlay { sheet.fill(.black).blendMode(.destinationOut) }
            .frame(width: 2 * Radius.sheet + 2, height: 2 * Radius.sheet + 2)
            .padding(Elevation.panel.reach)
            .compositingGroup()
            .environment(\.colorScheme, palette.dark ? .dark : .light)
            .withPalette())
        renderer.scale = scale
        return renderer.cgImage!
    }
}

/// 窗口的那张天（`SkyPeriod.windowAsset`），与手机 Cue 页同一个时段、同一种网点。右下角对着窗口的右下角铺，改窗口大小只是多露、少露一截，不重新抖动；
/// Cue 站的那朵云画在图里，落在 Cue 那一栏正中（`cloud`）。比图还大的窗口才整张放大。
struct WindowSky: View {
    let window: CGSize
    var onDraw: (CGImage) -> Void = { _ in }
    @Environment(\.palette) private var palette

    /// 图铺多大（一格网点一个像素）；云面在图里离右沿、离下沿多远。跟着图走（`window-sky.py`），换图时对一遍。
    private static let canvas = CGSize(width: 3520, height: 1800)
    private static let cloud = CGPoint(x: 200, y: 120)

    var body: some View {
        let frame = Self.frame(in: window)
        DitherImage(asset: CueSky.period(dark: palette.dark).windowAsset, placement: CGRect(origin: .zero, size: frame.size), size: frame.size, onDraw: onDraw)
            .offset(x: frame.minX, y: frame.minY)
            .frame(width: window.width, height: window.height, alignment: .topLeading)
    }

    static func frame(in window: CGSize) -> CGRect {
        let scale = max(1, window.width / canvas.width, window.height / canvas.height)
        return CGRect(
            x: window.width - WideMetrics.cue / 2 - (canvas.width - cloud.x) * scale, y: window.height - CueSky.windowFloor - (canvas.height - cloud.y) * scale,
            width: canvas.width * scale, height: canvas.height * scale)
    }
}

/// 同一片天糊成的颜色，蒙一层薄的页底色：小字垫在它上面。取的是已经抖好的那张，颜色与清的天是同一份，两处接得上。
struct SkyHaze: View {
    let image: CGImage?
    let window: CGSize
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if reduceTransparency {
            palette.sidebar
        } else if let image {
            let frame = WindowSky.frame(in: window)
            Image(decorative: image, scale: 1).resizable().frame(width: frame.width, height: frame.height)
                .offset(x: frame.minX, y: frame.minY)
                .frame(width: window.width, height: window.height, alignment: .topLeading)
                .overlay(palette.skyVeil)
        } else {
            palette.sidebar
        }
    }

    /// 缩到八分之一存着：反正是糊的，放大看不出。
    @concurrent nonisolated static func draw(_ sky: CGImage) async -> CGImage? {
        let small = CGRect(x: 0, y: 0, width: sky.width / 8, height: sky.height / 8)
        let blurred = CIImage(cgImage: sky).clampedToExtent().applyingGaussianBlur(sigma: 14).transformed(by: CGAffineTransform(scaleX: 1 / 8, y: 1 / 8))
        return CIContext().createCGImage(blurred, from: small)
    }
}
