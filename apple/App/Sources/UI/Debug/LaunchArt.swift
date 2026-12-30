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
    /// 小组件里跑不了显卡抖网点（`DitherGPU`）：在这里按 Cue 页同一套取景（`CueSky.Sky`）与同一个着色器抖好，一格一像素存下，小组件按最近邻放大（`WidgetSky`）；锁屏卡底上的浪（`LockSwell`）也这样来。
    /// 存下的 8 张天（`WidgetArt.xcassets/WidgetSky`）与 4 张浪（`LockSwell`）跟着这些变，改了任一处要带 `-CuePadWidgetArt <目录>` 在 iOS 上重跑一遍、拷回去：
    /// Cue 页的天（`CueStage` 里的图、`CueSky.Sky` 的云面与比例）、抖网点的着色器（`DitherGPU`，取色与阈值表）、时段（`SkyPeriod`）、
    /// 小组件的取景（`WidgetSky.Shape` 的 size、perch、cloud）；等你的卡底下的浪（`GrainGPU` 的 wave）、卡的底色与照它挑的四档（`Palette.signal`、`swells`）。不重跑：小组件的天与 Cue 页对不上；改了 perch、cloud，Cue 站不到云上；
    /// 加了时段，那一段小组件没有底图（一片空）；卡换了底色，浪还是旧的那个色。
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
                write(image, WidgetSky.asset(period, shape), to: folder)
            }
        }
        for (tone, ramp) in swells {
            guard let image = try? await swell(ramp) else { return }
            write(image, LockSwell.asset(tone)!, to: folder)
        }
    }

    /// 浪从浅到深的四档，都比同一种卡的底（`Palette.signal`）深
    private static let swells: [(CueNow.Tone, [UInt32])] = [
        (.asks, [0xFB6C22, 0xEE5514, 0xD9400A, 0xBE2F05]), (.done, [0x4BB07E, 0x37A070, 0x238A5D, 0x0F7049]),
        (.failed, [0xA82A56, 0x972048, 0x82163B, 0x6B0E2F]), (.moving, [0x3049A0, 0x293F91, 0x21347E, 0x192969]),
    ]

    /// 锁屏卡底上的浪：等你的卡底下同一个着色器、从右下角涌上来的那一种，停在好看的一刻，让开左边那一列字
    private static func swell(_ ramp: [UInt32]) async throws -> CGImage {
        let size = LockSwell.size, grain: CGFloat = 1.5, depth: CGFloat = 114, words = CGSize(width: 170, height: size.height)
        let sheet = WaveSea.Sheet(width: Int(size.width * grain), height: Int(size.height * grain)), top = size.height - depth
        await GrainGPU.shared.warm()
        try await GrainGPU.shared.queue.compute(GrainGPU.shared.wave!, width: sheet.texture.width, height: sheet.texture.height) { encoder in
            var uniforms = WaveSea.Uniforms(
                origin: .zero, rise: UInt32(top * grain), depth: Float(depth), grain: Float(grain), moment: 2.2, words: 1, width: Float(size.width), surges: true)
            let ramp = ramp.map { SIMD4(Float($0 >> 16 & 0xFF) / 255, Float($0 >> 8 & 0xFF) / 255, Float($0 & 0xFF) / 255, 1) }
            var clear = SIMD4(Float(words.width / 2), Float(words.height / 2 - top), Float(words.width / 2), Float(words.height / 2))
            encoder.setTexture(sheet.texture, index: 0)
            encoder.setBytes(&uniforms, length: MemoryLayout<WaveSea.Uniforms>.stride, index: 0)
            encoder.setBytes(&clear, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
            encoder.setBytes(ramp, length: ramp.count * MemoryLayout<SIMD4<Float>>.stride, index: 2)
        }
        return sheet.image
    }
}

private extension WaveSea.Sheet {
    var image: CGImage {
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        return CGContext(
            data: surface.baseAddress, width: texture.width, height: texture.height, bitsPerComponent: 8, bytesPerRow: surface.bytesPerRow, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!.makeImage()!
    }
}
#endif
#endif
