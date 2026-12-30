import Observation
import SwiftUI

/// Cue 带走的那朵云：从已经画好的天上剪下来的、它平时站的那一朵，照轮廓取，边上散成颗粒；落回去时一粒一粒对得上。
struct CueCloud: View {
    static let size = CGSize(width: 300, height: 88)
    /// 云面离这一块的上沿多远
    static let surface: CGFloat = 18

    /// 天画好、换了时段时各剪一次。不另画一份：再读一遍原图，启动时的内存多占九十多兆。
    @Observable final class Cut {
        static let shared = Cut()
        fileprivate private(set) var image: CGImage?

        /// grain：天上一粒多大（点）；surface：云面正中在这张天里的哪一点
        func take(from sky: CGImage, grain: CGFloat, surface: CGPoint) {
            let corner = CGPoint(x: surface.x - CueCloud.size.width / 2, y: surface.y - CueCloud.surface)
            let area = CGRect(x: (corner.x / grain).rounded(), y: (corner.y / grain).rounded(), width: (CueCloud.size.width / grain).rounded(), height: (CueCloud.size.height / grain).rounded())
            guard let cloud = sky.cropping(to: area) else { return }
            image = cloud.masking(outline(grain))
        }

        @ObservationIgnored private var traced: (grain: CGFloat, outline: CGImage)?

        private func outline(_ grain: CGFloat) -> CGImage {
            if let traced, traced.grain == grain { return traced.outline }
            let outline = CueCloud.trace(grain)
            traced = (grain, outline)
            return outline
        }
    }

    var body: some View {
        ZStack { if let image = Cut.shared.image { Image(decorative: image, scale: 1).interpolation(.none).resizable() } }
            .frame(width: Self.size.width, height: Self.size.height)
    }

    /// 四个时段的云都盖得住的轮廓（点）：一团一团的椭圆，底是平的
    private static let puffs = [
        CGRect(x: 91, y: 11, width: 86, height: 78), CGRect(x: 45, y: 34, width: 36, height: 40), CGRect(x: 66, y: 36, width: 30, height: 40),
        CGRect(x: 168, y: 27, width: 42, height: 50), CGRect(x: 202, y: 35, width: 38, height: 42), CGRect(x: 30, y: 46, width: 80, height: 32),
        CGRect(x: 190, y: 45, width: 82, height: 32), CGRect(x: 66, y: 34, width: 100, height: 52), CGRect(x: 132, y: 36, width: 96, height: 47),
    ]
    private static let floor = (from: 68.0, to: 88.0)

    /// 一粒一像素，边上按随机数散开。`CGImage` 的遮罩：0 是留、255 是去
    fileprivate static func trace(_ grain: CGFloat) -> CGImage {
        let width = Int((size.width / grain).rounded()), height = Int((size.height / grain).rounded())
        let pixels = (0..<height).flatMap { y in
            (0..<width).map { x -> UInt8 in
                let at = CGPoint(x: (Double(x) + 0.5) * grain, y: (Double(y) + 0.5) * grain)
                let inside = puffs.map { 1 - pow((at.x - $0.midX) / $0.width * 2, 2) - pow((at.y - $0.midY) / $0.height * 2, 2) }.max()!
                let ink = min(inside * 3.2, (floor.to - at.y) / (floor.to - floor.from))
                return DotField.noise(x, y) < ink ? 0 : 255
            }
        }
        return CGImage(
            maskWidth: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
            provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil, shouldInterpolate: false)!
    }
}
