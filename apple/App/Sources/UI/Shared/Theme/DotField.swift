import SwiftUI

/// 粗网点的画法：按格画点，一格 2 点，每格的亮度按 `Halftone` 那张抖动表量化成三档（灭、半亮、全亮）。
nonisolated enum DotField {
    static let cell: CGFloat = 2

    /// 连续的亮度（0 到 1）量化成三档里的哪一档
    static func level(_ light: Double, _ x: Int, _ y: Int) -> Int { min(Int(light * 2 + Halftone.bayer(x, y)), 2) }

    /// 一格 `pixels` 个像素里点占哪几个：四分之三，留缝才读得出是一颗颗的点。
    static func dot(_ pixels: Int) -> Range<Int> {
        let gap = max(1, (pixels + 2) / 4), inset = gap / 2
        return inset..<inset + max(1, pixels - gap)
    }

    /// 按格画点：`level` 说这一格是哪一档，nil 不画。`pixels` 是一格几个像素。
    static func paint(columns: Int, rows: Int, pixels: Int, color: Color.Resolved, levels: [Float], level: (Int, Int) -> Int?) -> CGImage {
        let stride = columns * pixels
        let dot = dot(pixels)
        let context = CGContext(
            data: nil, width: stride, height: rows * pixels, bitsPerComponent: 8, bytesPerRow: stride * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        var inks = levels.map { level in
            let alpha = color.opacity * level
            return [alpha, color.red * alpha, color.green * alpha, color.blue * alpha].reduce(UInt32(0)) { $0 << 8 | UInt32(max(0, min($1, 1)) * 255 + 0.5) }
        }
        let bytes = context.data!
        for y in 0..<rows {
            for x in 0..<columns {
                guard let level = level(x, y) else { continue }
                let corner = (y * pixels + dot.lowerBound) * stride + x * pixels + dot.lowerBound
                for row in 0..<dot.count { memset_pattern4(bytes + (corner + row * stride) * 4, &inks[level], dot.count * 4) }
            }
        }
        return context.makeImage()!
    }

    static func noise(_ x: Int, _ y: Int) -> Double {
        let v = sin(Double(x) * 12.9898 + Double(y) * 78.233 + 264.033) * 43758.5453
        return v - v.rounded(.down)
    }
}
