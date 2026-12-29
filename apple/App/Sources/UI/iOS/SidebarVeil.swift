#if os(iOS)
import SwiftUI

/// 侧栏底下那层：左边是此刻的天（Cue 页的那张，`SkyPeriod`）糊成的一片颜色，三格拉出来都是这一片；
/// 过了侧栏里的字它就淡掉、不到屏的右沿淡完，右边空着的一条里底下那一页透上来（它自己糊着，`NarrowRoot`）。淡掉的那道边是一条起伏的软边（`edge`），不是一条竖线（被说生硬）。
/// 天是这一层自己带的，不靠那一页透上来：进展、项目两格的页底是灰的，透上来只有一片灰白。
/// 天与那道边各画一次、存成小图铺开，不蒙毛玻璃、不在遮罩里糊：毛玻璃带一层发白的底，把透上来的颜色冲淡；现糊的遮罩每帧都要重算。
/// 否决过把整层画一次成图（`drawingGroup`）：模拟器 Release 上开合的主线程指令多一半、滑动掉帧。
struct SidebarVeil: View {
    let period: SkyPeriod
    /// 侧栏拉出了几成（`NarrowSlide.progress`）。
    let progress: CGFloat
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var drawn: Drawn?
    /// 左边的安全区（横屏时刘海那一侧）：那一整张从它的里沿算起，外面那一条补满天色。
    @State private var lead: CGFloat = 0

    private struct Drawn {
        let haze: CGImage
        let edge: CGImage
    }

    var body: some View {
        ZStack {
            if reduceTransparency {
                // 实底不留右边那一条：整屏一张，从左边外面进来（按那一整张的宽铺的话，右边露出一条糊着的页、一道竖直的硬边）
                palette.desk.visualEffect { effect, proxy in effect.offset(x: (progress - 1) * proxy.size.width) }
            } else if let drawn {
                let sky = Color.clear.overlay { Image(decorative: drawn.haze, scale: 1).resizable().scaledToFill() }.clipped()
                // 右边空着的那一条里也留一层薄的天色：全空的话那一页的颜色与天色各是各的，接不上。它铺满整屏、原地显出来，不跟着幕铺开：
                // 跟着的话它的右沿就是幕的右沿，滑到一半是一道竖线
                sky.opacity(Self.wash * progress)
                // 幕与侧栏是一整张，一起平移：软边的形状不变，一直领在侧栏那一列前面。
                // 否决过跟着拉出几成把它横着压窄来铺：压到一半软边成了一条直线
                sky.mask { Image(decorative: drawn.edge, scale: 1).resizable() }
                    .visualEffect { [lead] effect, proxy in Self.slid(effect, progress, in: proxy.size.width, lead: lead) }
                if lead > 0 {
                    sky.mask(alignment: .leading) { Rectangle().frame(width: lead) }
                        .visualEffect { [lead] effect, proxy in effect.offset(x: NarrowSlide.shift(progress, in: proxy.size.width, lead: lead)) }
                }
            }
        }
        .ignoresSafeArea()
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.leading } action: { lead = $0 }
        .task(id: job) { [job] in drawn = await Self.draw(job) ?? drawn }
    }

    private static let wash = 0.3

    /// 幕铺成那一整张的宽（`NarrowSlide.span`，从左沿横着缩放：天是糊的，压窄了看不出），再跟着侧栏平移。
    nonisolated private static func slid(_ effect: EmptyVisualEffect, _ progress: CGFloat, in width: CGFloat, lead: CGFloat) -> some VisualEffect {
        effect.scaleEffect(x: NarrowSlide.span(in: width) / width, anchor: .leading).offset(x: lead + NarrowSlide.shift(progress, in: width, lead: lead))
    }

    /// 天画得很小：反正要糊开，铺满时再拉大。明暗收匀同宽屏的会话条（`SkyHaze`）。不在主线程做，不进启动的第一帧。
    private static func draw(_ job: DitherGPU.Job) async -> Drawn? {
        guard let edge = await Task.detached(operation: { edge }).value, let haze = try? await DitherGPU.shared.render(job) else { return nil }
        return Drawn(haze: haze, edge: edge)
    }

    /// 出图一格合原图 16 个像素
    private var job: DitherGPU.Job {
        let cells = SIMD2<Float>(64, 96)
        return DitherGPU.Job(
            asset: period.asset(wide: false), width: UInt32(cells.x), height: UInt32(cells.y), origin: .zero, extent: cells, cell: 1, fade: 0,
            haze: .init(tone: palette.haze, step: Self.step))
    }

    private static let step: Float = 96

    /// 蒙到哪为止：左边实、右边空，交界是两道波叠出来的一条曲线，沿着它从实到空匀着淡过去（`soft` 那么宽）；拉伸到那一整张用（`slid`），横竖都按它的比例算。
    /// 淡过去的那一段要比起伏的摆幅窄（现在摆幅约是它的一倍）：宽过摆幅时起伏被淡出吃掉，看着仍是一条竖直的边，拖到一半最明显。
    /// 曲线摆在两头之间，摆幅是剩下的：最靠左的谷底在侧栏那一列的右沿往里一点就开始淡（`inset`，列宽的几成：行尾的字离列的右沿还有一档边距，
    /// 淡到那里字底下仍是蒙满的；等到列的右沿外才淡的那版，天色多蒙出去一截）；最靠右的波峰正好在图的右沿淡完。这张图跟着侧栏平移，滑到一半时它的右沿在屏幕中间，没淡完的会被切成一道竖线
    ///（画一条硬边再高斯糊开、波峰顶到右沿的那版就是：真机上被说"末端有一条竖线"；高斯的尾巴没有尽头，所以逐点算）。
    nonisolated private static var edge: CGImage? {
        let width = 96, height = 208, soft = 0.11, inset = 0.06
        let trough = (1 - inset) / NarrowSlide.sheet + soft / 2, crest = 1 - soft / 2
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for row in 0..<height {
            let y = Double(row) / Double(height)
            let wave = 0.7 * sin(2 * .pi * (0.9 * y + 0.08)) + 0.3 * sin(2 * .pi * (2.3 * y + 0.4))
            let middle = (trough + crest) / 2 + (crest - trough) / 2 * wave
            for column in 0..<width {
                let gone = min(max(((Double(column) + 0.5) / Double(width) - middle) / soft + 0.5, 0), 1)
                let left = UInt8((1 - gone * gone * (3 - 2 * gone)) * 255)
                for channel in 0..<4 { pixels[(row * width + column) * 4 + channel] = left }
            }
        }
        return pixels.withUnsafeMutableBytes { bytes in
            CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
    }
}
#endif
