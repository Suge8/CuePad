import SwiftUI

/// 整个宽屏窗口底下的一片天：各块是浮在它上面的纸，会话条、看板与 Cue 直接待在天上，没有自己的板。
/// 会话条与看板写字的那两列，天是糊开、蒙一层薄雾的（`SkyHaze`，同手机的侧栏）：一行行小字压在清晰的网点上读不出来（做成画面比过）。
/// 会话条的雾往右淡进清的天，淡的那一截平时在纸底下，看板那一页上就在航迹左边，收得短；iPad 顶上状态栏那一条也蒙着，状态栏的字不分左右都读得出。
struct WideSky: View {
    let sizes: WideMetrics
    /// 状态栏占的那一截，纸从它下面起
    let head: CGFloat
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    private static let fade: CGFloat = 160
    private static let shortFade: CGFloat = 40
    private static let headFade: CGFloat = 40

    var body: some View {
        GeometryReader { room in
            let window = room.size
            ZStack(alignment: .topLeading) {
                WindowSky(window: window) { CueOpening.shared.drewSky() }
                Group {
                    SkyHaze(window: window).mask(alignment: .topLeading) { veiled }
                    palette.boardVeil.mask(alignment: .topLeading) { board }
                }
                // 看板那一块滑动时雾跟着走（同一条弹簧，`WideSlide`）；换页时淡
                .animation(Motion.nudge, value: sizes.shape).animation(Motion.fade, value: sizes.onSky)
                #if os(iOS)
                // 状态栏的字一半压在会话条的雾上、一半压在清的天上，系统只给一种颜色：这一条再蒙一层，两头都够浅（深色外观都够深）
                LinearGradient(colors: [palette.skyVeil, .clear], startPoint: .init(x: 0.5, y: head / (head + Self.headFade)), endPoint: .bottom).frame(height: head + Self.headFade)
                #endif
                if workspace.cue.asleep { palette.backdrop }
                ForEach(sizes.onSky ? 0..<0 : sizes.widths.indices, id: \.self) { index in
                    SheetShade()
                        .frame(width: sizes.width(index), height: max(0, window.height - head - 2 * sizes.margin))
                        .offset(x: sizes.origin(index), y: head + sizes.margin)
                }
            }
            .frame(width: window.width, height: window.height, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .readerHidden(true)
    }

    private var board: some View {
        BoardVeil(metrics: BoardMetrics(width: sizes.width(0))).liftsWhenBlank().padding(.leading, sizes.origin(0)).opacity(sizes.onSky ? 1 : 0)
    }

    private var veiled: some View {
        ZStack(alignment: .topLeading) {
            let fade = sizes.onSky ? Self.shortFade : Self.fade
            LinearGradient(stops: [.init(color: .black, location: Chrome.rail / (Chrome.rail + fade)), .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing)
                .frame(width: Chrome.rail + fade).offset(x: sizes.railAway ? -Chrome.rail - fade : 0)
            board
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
    var hazy = false
    var onDraw: () -> Void = {}
    @Environment(\.palette) private var palette

    /// 图铺多大（一格网点一个像素）；云面在图里离右沿、离下沿多远。图照这几个数画（`window-sky.py` 从这里读），改了要重跑它。
    private static let canvas = CGSize(width: 3520, height: 1800)
    private static let cloud = CGPoint(x: 200, y: 120)

    var body: some View {
        let scale = max(1, window.width / Self.canvas.width, window.height / Self.canvas.height)
        let sky = CGRect(
            x: window.width - WideMetrics.cue / 2 - (Self.canvas.width - Self.cloud.x) * scale,
            y: window.height - CueSky.windowFloor - (Self.canvas.height - Self.cloud.y) * scale,
            width: Self.canvas.width * scale, height: Self.canvas.height * scale)
        let hidden = Self.hidden(of: sky, in: window)
        DitherImage(
            asset: CueSky.period(dark: palette.dark).windowAsset, placement: CGRect(x: -hidden.width, y: -hidden.height, width: sky.width, height: sky.height),
            size: CGSize(width: sky.width - hidden.width, height: sky.height - hidden.height), hazy: hazy,
            clouds: sky.height - hidden.height - Self.cloud.y * scale, onDraw: onDraw)
            .offset(x: sky.minX + hidden.width, y: sky.minY + hidden.height)
            .frame(width: window.width, height: window.height, alignment: .topLeading)
    }

    /// 图的左边、上边各有多少窗口开到最大也露不出来，不画：整张抖出来常驻多二十多兆。按屏幕算、不按窗口此刻的大小算，拖大窗口时露出来的早就画好了。
    /// 舍成网点那张表的整数倍（8 格），不管从哪儿画起，网点都落在同样的位置。
    private static func hidden(of sky: CGRect, in window: CGSize) -> CGSize {
        #if os(macOS)
        let screens = NSScreen.screens.map(\.frame.size)
        #else
        let screens = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.bounds.size }.flatMap { [$0, CGSize(width: $0.height, height: $0.width)] }
        #endif
        let table = DitherGPU.cell * 8
        func past(_ start: CGFloat, _ window: CGFloat, _ screens: [CGFloat]) -> CGFloat {
            max(0, ((window - (screens + [window]).max()! - start) / table).rounded(.down) * table)
        }
        return CGSize(width: past(sky.minX, window.width, screens.map(\.width)), height: past(sky.minY, window.height, screens.map(\.height)))
    }
}

/// 同一片天糊开，蒙一层薄的页底色：小字垫在它上面。
struct SkyHaze: View {
    let window: CGSize
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if reduceTransparency {
            palette.sidebar
        } else {
            WindowSky(window: window, hazy: true).overlay(palette.skyVeil)
        }
    }
}
