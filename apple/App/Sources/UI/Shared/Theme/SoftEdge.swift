import SwiftUI

/// 糊开的天与清的天之间那道起伏的软边（手机的侧栏 `SidebarVeil`、看板写字的那一列 `BoardVeil`）：两道波叠出来的一条曲线，沿着它从实到空匀着淡过去；一条竖直的边被说生硬。
/// 淡过去的那一段要比起伏的摆幅窄：宽过摆幅时起伏被淡出吃掉，看着仍是一条竖直的边。
/// 逐点算，不画一条硬边再高斯糊开：高斯的尾巴没有尽头，图的边沿切出一道竖线（真机上被说"末端有一条竖线"）。
nonisolated enum SoftEdge {
    /// 曲线在 `y` 处偏到哪，-1 到 1
    static func wave(_ y: Double) -> Double { 0.7 * sin(2 * .pi * (0.9 * y + 0.08)) + 0.3 * sin(2 * .pi * (2.3 * y + 0.4)) }

    /// 一张只有浓淡的图，`solid` 那一侧是实的。`middle` 说这一行（从上往下 0 到 1）淡到一半在哪，与 `soft`（淡过去的那一段多宽）都是图宽的几成。
    static func draw(columns: Int, rows: Int, solid: HorizontalEdge = .leading, soft: Double, middle: (Double) -> Double) -> CGImage? {
        var pixels = [UInt8](repeating: 0, count: columns * rows * 4)
        for row in 0..<rows {
            let middle = middle(Double(row) / Double(rows))
            for column in 0..<columns {
                let past = ((Double(column) + 0.5) / Double(columns) - middle) / soft, gone = min(max((solid == .leading ? past : -past) + 0.5, 0), 1)
                let left = UInt8((1 - gone * gone * (3 - 2 * gone)) * 255)
                for channel in 0..<4 { pixels[(row * columns + column) * 4 + channel] = left }
            }
        }
        return pixels.withUnsafeMutableBytes { bytes in
            CGContext(
                data: bytes.baseAddress, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: columns * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
    }
}
