#if os(iOS)
import CoreImage
import SwiftUI

/// 侧栏底下那层：左边是此刻的天（Cue 页的那张，`CueSky.Period`）糊成的一片颜色，三格拉出来都是这一片，字底下再垫一层薄的页底色；
/// 过了侧栏那一列的右沿它淡掉，右边空着的一条里底下那一页透上来（它自己糊着，`NarrowRoot`）。淡掉的那道边是一条起伏的软边（`edge`），不是一条竖线（被说生硬）。
/// 天是这一层自己带的，不靠那一页透上来：进展、项目两格的页底是灰的，透上来只有一片灰白。
/// 天与那道边各画一次、存成小图铺开，不蒙毛玻璃、不在遮罩里糊：毛玻璃带一层发白的底，把透上来的颜色冲淡；现糊的遮罩每帧都要重算。
/// 否决过把整层画一次成图（`drawingGroup`）：模拟器 Release 上开合的主线程指令多一半、滑动掉帧。
struct SidebarVeil: View {
    let period: CueSky.Period
    /// 侧栏拉出了几成（`NarrowSlide.progress`）。
    let progress: CGFloat
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var drawn: Drawn?

    private struct Drawn {
        let haze: CGImage
        let edge: CGImage
    }

    var body: some View {
        ZStack {
            if reduceTransparency {
                palette.desk.visualEffect { effect, proxy in effect.offset(x: NarrowSlide.shift(progress, in: proxy.size.width)) }
            } else if let drawn {
                let sky = Color.clear.overlay { Image(decorative: drawn.haze, scale: 1).resizable().scaledToFill() }.clipped().overlay(palette.veilGlass)
                // 右边空着的那一条里也留一层薄的天色：全空的话那一页的颜色与天色各是各的，接不上。它铺满整屏、原地显出来，不跟着幕铺开：
                // 跟着的话它的右沿就是幕的右沿，滑到一半是一道竖线
                sky.opacity(Self.wash * progress)
                // 幕与侧栏是一整张，一起平移（`NarrowSlide.shift`）：软边的形状不变，一直领在侧栏那一列前面。
                // 否决过把它横着压窄来铺：压到一半软边成了一条直线
                sky.mask { Image(decorative: drawn.edge, scale: 1).resizable() }
                    .visualEffect { effect, proxy in effect.offset(x: NarrowSlide.shift(progress, in: proxy.size.width)) }
            }
        }
        .ignoresSafeArea()
        .task(id: period) { drawn = await Self.draw(asset: period.asset(wide: false)) }
    }

    private static let wash = 0.25

    /// 都画得很小再糊：反正要糊开，天的原图解开常驻 6 MB（收着也占着）。不在主线程做，不进启动的第一帧。
    @concurrent nonisolated private static func draw(asset: String) async -> Drawn? {
        guard let sky = UIImage(named: asset)?.preparingThumbnail(of: CGSize(width: 64, height: 96))?.cgImage, let shape = edge.cgImage else { return nil }
        let context = CIContext()
        func soft(_ image: CGImage, sigma: Double) -> CGImage? {
            let frame = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            return context.createCGImage(CIImage(cgImage: image).clampedToExtent().applyingGaussianBlur(sigma: sigma), from: frame)
        }
        guard let haze = soft(sky, sigma: 10), let edge = soft(shape, sigma: 5) else { return nil }
        return Drawn(haze: haze, edge: edge)
    }

    /// 蒙到哪为止：左边实、右边空，交界是两道波叠出来的一条曲线，拉伸到整屏用（横竖都按屏的比例算）。
    /// 曲线的中线在侧栏那一列的右沿（`NarrowSlide.column`）外 0.12，两道波合起来最多往左摆 0.1：最靠左的谷底也在那一列之外，字底下都是蒙满的。
    nonisolated private static var edge: UIImage {
        let size = CGSize(width: 96, height: 208), format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let path = UIBezierPath()
            path.move(to: .zero)
            for step in 0...Int(size.height) {
                let y = Double(step) / size.height
                let x = NarrowSlide.column + 0.12 + 0.07 * sin(2 * .pi * (0.9 * y + 0.08)) + 0.03 * sin(2 * .pi * (2.3 * y + 0.4))
                path.addLine(to: CGPoint(x: x * size.width, y: Double(step)))
            }
            path.addLine(to: CGPoint(x: 0, y: size.height))
            path.close()
            context.cgContext.addPath(path.cgPath)
            context.cgContext.fillPath()
        }
    }
}
#endif
