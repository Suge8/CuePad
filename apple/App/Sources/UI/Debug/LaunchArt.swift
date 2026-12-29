#if DEBUG
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

extension DebugScene {
    /// 启动图与开门前第一帧同一套摆法（`OpeningDoor.Stage`）、同一张米白字标（`OpeningLight.still`）；系统把图摆在屏幕正中，图就裁成以整组为中心的最小一块。
    static func launchArtIfAsked() {
        guard let folder = args.launchArt else { return }
        let mark = OpeningLight.still(.launch)
        for scale in [2, 3] {
            let s = CGFloat(scale), cue = CueOpening.standing(scale: s), probe = OpeningDoor.Stage(in: .zero, scale: s, up: 1), box = CueOpening.bled(probe.cue).union(probe.mark)
            let half = CGSize(width: max(-box.minX, box.maxX), height: max(-box.minY, box.maxY))
            let pixels = (width: Int((2 * half.width * s).rounded(.up)), height: Int((2 * half.height * s).rounded(.up)))
            let stage = OpeningDoor.Stage(in: CGRect(x: 0, y: 0, width: CGFloat(pixels.width) / s, height: CGFloat(pixels.height) / s), scale: s, up: 1)
            let context = CGContext(
                data: nil, width: pixels.width, height: pixels.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.scaleBy(x: s, y: s)
            context.interpolationQuality = .high
            context.draw(cue, in: CueOpening.bled(stage.cue))
            context.interpolationQuality = .none
            context.draw(mark, in: stage.mark)
            let url = URL(fileURLWithPath: folder).appending(path: "launch-stage@\(scale)x.png")
            let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(destination, context.makeImage()!, nil)
            CGImageDestinationFinalize(destination)
        }
    }
}

#if os(iOS)
extension DebugScene {
    /// 小组件里跑不了显卡抖网点（`DitherGPU`）：在这里按 Cue 页同一套取景（`CueSky.Sky`）与同一个着色器抖好，一格一像素存下，小组件按最近邻放大（`WidgetSky`）。
    /// 存下的 8 张（`WidgetArt.xcassets/WidgetSky`）跟着这些变，改了任一处要带 `-CuePadWidgetArt <目录>` 在 iOS 上重跑一遍、拷回去：
    /// Cue 页的天（`CueStage` 里的图、`CueSky.Sky` 的云面与比例）、抖网点的着色器（`DitherGPU`，取色与阈值表）、时段（`SkyPeriod`）、
    /// 小组件的取景（`WidgetSky.Shape` 的 size、perch、cloud）。不重跑：小组件的天与 Cue 页对不上；改了 perch、cloud，Cue 站不到云上；
    /// 加了时段，那一段小组件没有底图（一片空）。
    /// 构建时生成不了：着色器在 App 进程里运行时编、要显卡，构建脚本里没有这份代码能跑的地方；小组件在后台进程里，系统不让它往显卡交活；
    /// 照着 CPU 再写一份抖网点就是第二份画法。
    static func widgetArtIfAsked() async {
        guard let folder = args.widgetArt else { return }
        for period in SkyPeriod.allCases {
            for shape in WidgetSky.Shape.allCases {
                // Cue 页的取景（`CueSky.Sky`）给 200pt 的全身像留了地方，小组件里的小人小得多：同一条云面（`line`），按这里的高另算。
                // 图的正中就是脚下那朵云：横着挪到 `cloud` 那一处
                let size = shape.size, wide = shape == .wide, cell = DitherGPU.cell, aspect = wide ? CueSky.Sky.wideAspect : CueSky.Sky.tallAspect
                let height = max(size.width * aspect, shape.perch / CueSky.Sky.line), width = height / aspect
                let placement = CGRect(x: shape.cloud * size.width - width / 2, y: shape.perch - height * CueSky.Sky.line, width: width, height: height)
                let job = DitherGPU.Job(
                    asset: period.asset(wide: wide), width: UInt32(size.width / cell), height: UInt32(size.height / cell),
                    origin: SIMD2(Float(placement.minX), Float(placement.minY)), extent: SIMD2(Float(placement.width), Float(placement.height)),
                    cell: Float(cell), fade: 0)
                guard let image = try? await DitherGPU.shared.render(job) else { return }
                let url = URL(fileURLWithPath: folder).appending(path: "\(WidgetSky.asset(period, shape)).png")
                let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
                CGImageDestinationAddImage(destination, image, nil)
                CGImageDestinationFinalize(destination)
            }
        }
    }
}
#endif
#endif
