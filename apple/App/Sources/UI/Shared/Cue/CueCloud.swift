import Observation
import SwiftUI

/// Cue 带走的那朵云：从已经画好的天上剪下来的、它平时站的那一朵，照轮廓取，边上按网点散开；落回去时一格一格对得上。
struct CueCloud: View {
    static let size = CGSize(width: 300, height: 88)
    /// 云面离这一块的上沿多远
    static let surface: CGFloat = 18

    /// 天画好、换了时段时各剪一次。不另画一份：再读一遍原图，启动时的内存多占九十多兆。
    @Observable final class Cut {
        static let shared = Cut()
        fileprivate private(set) var image: CGImage?

        /// surface：云面正中在这张天里的哪一点
        func take(from sky: CGImage, surface: CGPoint) {
            let cell = DitherGPU.cell, corner = CGPoint(x: surface.x - CueCloud.size.width / 2, y: surface.y - CueCloud.surface)
            image = sky.cropping(to: CGRect(
                x: (corner.x / cell).rounded(), y: (corner.y / cell).rounded(), width: CueCloud.size.width / cell, height: CueCloud.size.height / cell))
        }
    }

    var body: some View {
        ZStack { if let image = Cut.shared.image { Image(decorative: image, scale: 1 / DitherGPU.cell).interpolation(.none).resizable() } }
            .frame(width: Self.size.width, height: Self.size.height)
            .mask { Image(decorative: Self.outline, scale: 1 / DitherGPU.cell).interpolation(.none).resizable() }
    }

    /// 四个时段的云都盖得住的轮廓（点）：一团一团的椭圆，底是平的
    private static let puffs = [
        CGRect(x: 91, y: 11, width: 86, height: 78), CGRect(x: 45, y: 34, width: 36, height: 40), CGRect(x: 66, y: 36, width: 30, height: 40),
        CGRect(x: 168, y: 27, width: 42, height: 50), CGRect(x: 202, y: 35, width: 38, height: 42), CGRect(x: 30, y: 46, width: 80, height: 32),
        CGRect(x: 190, y: 45, width: 82, height: 32), CGRect(x: 66, y: 34, width: 100, height: 52), CGRect(x: 132, y: 36, width: 96, height: 47),
    ]
    private static let floor = (from: 68.0, to: 88.0)

    /// 一格一像素，按天空同一张网点表取舍
    private static let outline: CGImage = {
        let width = Int(size.width / DitherGPU.cell), height = Int(size.height / DitherGPU.cell)
        let pixels = (0..<height).flatMap { y in
            (0..<width).flatMap { x in
                let at = CGPoint(x: (Double(x) + 0.5) * DitherGPU.cell, y: (Double(y) + 0.5) * DitherGPU.cell)
                let inside = puffs.map { 1 - pow((at.x - $0.midX) / $0.width * 2, 2) - pow((at.y - $0.midY) / $0.height * 2, 2) }.max()!
                let ink = min(inside * 5, (floor.to - at.y) / (floor.to - floor.from))
                return [UInt8](repeating: Halftone.bayer(x, y) < ink ? 255 : 0, count: 4)
            }
        }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: CGDataProvider(data: Data(pixels) as CFData)!,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }()
}
