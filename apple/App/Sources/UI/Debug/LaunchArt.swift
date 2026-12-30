#if DEBUG
import CueStore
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
            write(context.makeImage()!, "launch-stage@\(scale)x", to: folder)
        }
    }

    private static func write(_ image: CGImage, _ name: String, to folder: String) {
        let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: folder).appending(path: "\(name).png") as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
    }
}

#if os(iOS)
extension DebugScene {
    /// 小组件里跑不了显卡（`SkyGPU`）：在这里按 Cue 页同一套取景（`CueSky.Sky`）与同一个着色器画好，一粒一点存下，小组件按最近邻放大（`WidgetSky`）；锁屏卡底上的浪（`LockSwell`）也这样来。
    /// 存下的 8 张天（`WidgetArt.xcassets/WidgetSky`）、一张浪（`LockSwell`）与默认项目那片颜色的浓淡（`ProjectField`）跟着这些变，改了任一处要带 `-CuePadWidgetArt <目录>` 在 iOS 上重跑一遍、拷回去：
    /// Cue 页的天（`CueStage` 里的图、`CueSky.Sky` 的云面与比例）、细颗粒的着色器（`SkyGPU`）、时段（`SkyPeriod`）、
    /// 小组件的取景（`WidgetSky.Shape` 的 size、perch、cloud）；等你的卡底下的浪、项目的颜色（`GrainGPU` 的 wave、field）。不重跑：小组件的天与 Cue 页对不上；改了 perch、cloud，Cue 站不到云上；
    /// 加了时段，那一段小组件没有底图（一片空）；锁屏上的浪还是旧的样子。
    /// 构建时生成不了：着色器在 App 进程里运行时编、要显卡，构建脚本里没有这份代码能跑的地方；小组件在后台进程里，系统不让它往显卡交活；
    /// 照着 CPU 再写一份就是第二份画法。
    static func widgetArtIfAsked() async {
        guard let folder = args.widgetArt else { return }
        for period in SkyPeriod.allCases {
            for shape in WidgetSky.Shape.allCases {
                // Cue 页的取景（`CueSky.Sky`）给 200pt 的全身像留了地方，小组件里的小人小得多：同一条云面（`line`），按这里的高另算。
                // 图的正中就是脚下那朵云：横着挪到 `cloud` 那一处
                let size = shape.size, wide = shape == .wide, aspect = wide ? CueSky.Sky.wideAspect : CueSky.Sky.tallAspect
                let height = max(size.width * aspect, shape.perch / CueSky.Sky.line), width = height / aspect
                let placement = CGRect(x: shape.cloud * size.width - width / 2, y: shape.perch - height * CueSky.Sky.line, width: width, height: height)
                let job = SkyGPU.Job(
                    asset: period.asset(wide: wide), width: UInt32(size.width), height: UInt32(size.height),
                    origin: SIMD2(Float(placement.minX), Float(placement.minY)), extent: SIMD2(Float(placement.width), Float(placement.height)),
                    cell: 1, horizon: Float(shape.perch))
                guard let image = try? await SkyGPU.shared.render(job) else { return }
                write(image, WidgetSky.asset(period, shape), to: folder)
            }
        }
        let size = WidgetSky.Shape.wide.size, field = GrainGPU.Field(Project.defaultID, size: size, scale: 1)
        if let tones = try? await GrainGPU.shared.render(field) {
            write(CGImage(width: field.width, height: field.height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: field.width, space: CGColorSpace(name: CGColorSpace.linearGray)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: CGDataProvider(data: tones as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!, ProjectField.asset, to: folder)
        }
        if let swell = try? await swell() { write(swell, LockSwell.asset, to: folder) }
    }

    /// 锁屏卡底上的浪：等你的卡底下同一个着色器、从右下角涌上来的那一种，停在好看的一刻，让开左边那一列字。画成黑底上的白浪，多白就是多浓
    private static func swell() async throws -> CGImage {
        let size = LockSwell.size, grain: CGFloat = 1.5, depth: CGFloat = 114, words = CGSize(width: 170, height: size.height)
        let sheet = WaveSea.Sheet(width: Int(size.width * grain), height: Int(size.height * grain)), top = size.height - depth
        await GrainGPU.shared.warm()
        try await GrainGPU.shared.queue.compute(GrainGPU.shared.wave!, width: sheet.texture.width, height: sheet.texture.height) { encoder in
            var uniforms = WaveSea.Uniforms(
                origin: .zero, rise: UInt32(top * grain), depth: Float(depth), grain: Float(grain), moment: 2.2, words: 1, width: Float(size.width), surges: true)
            let ramp: [SIMD4<Float>] = [0.17, 0.42, 0.71, 1].map { SIMD4($0, $0, $0, 1) }
            var clear = SIMD4(Float(words.width / 2), Float(words.height / 2 - top), Float(words.width / 2), Float(words.height / 2))
            encoder.setTexture(sheet.texture, index: 0)
            encoder.setBytes(&uniforms, length: MemoryLayout<WaveSea.Uniforms>.stride, index: 0)
            encoder.setBytes(&clear, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
            encoder.setBytes(ramp, length: ramp.count * MemoryLayout<SIMD4<Float>>.stride, index: 2)
        }
        return sheet.mask
    }
}

private extension WaveSea.Sheet {
    var mask: CGImage {
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        let (width, height, source) = (texture.width, texture.height, surface.baseAddress.assumingMemoryBound(to: UInt8.self))
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height { for x in 0..<width { pixels[(y * width + x) * 4 + 3] = source[y * surface.bytesPerRow + x * 4] } }
        return context.makeImage()!
    }
}
#endif
#endif
