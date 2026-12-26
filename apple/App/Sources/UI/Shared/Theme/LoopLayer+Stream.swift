import QuartzCore
import SwiftUI

/// 航迹上往头里走的那道光（`BoardTrail`）：几粒亮点按格往右跳，跟尾巴上的点对着同一副格子。光走的是整截航迹那么长、各行同一刻走到同一处，
/// 尾巴短的行只在末尾那一段看得见它：一列行是同一道光扫过去。
/// 只挪一小块图、按尾巴的左头裁掉外面的：不用遮罩（多一趟离屏），十几行一起放也只是十几块几十点宽的图在换位置。
extension LoopLayer.Host {
    private static let streamPeriod = 3.6
    private static let light = (columns: 16, rows: 3)

    static func makeStream() -> CALayer {
        let clip = CALayer()
        clip.masksToBounds = true
        let light = CALayer()
        light.magnificationFilter = .nearest
        light.minificationFilter = .nearest
        light.anchorPoint = .zero
        clip.addSublayer(light)
        return clip
    }

    static func layoutStream(_ clip: CALayer, in bounds: CGRect, from start: CGFloat, color: CGColor?, scale: CGFloat) {
        guard let light = clip.sublayers?.first, let color, bounds.width > 0 else { return }
        let cell = DotField.cell, size = CGSize(width: CGFloat(Self.light.columns) * cell, height: CGFloat(Self.light.rows) * cell)
        let left = (start / cell).rounded() * cell, columns = Int(bounds.width / cell)
        clip.frame = CGRect(x: left, y: (bounds.height - size.height) / 2, width: bounds.width - left, height: size.height)
        light.bounds = CGRect(origin: .zero, size: size)
        light.contents = draw(color, pixels: Int(cell * scale))
        loop("position.x", every: streamPeriod, on: light) { CGFloat(Int($0 * Double(columns + Self.light.columns)) - Self.light.columns) * cell - left }
    }

    /// 前头亮、后面拖一截淡下去，上下两排只有前头几粒
    private static func draw(_ color: CGColor, pixels: Int) -> CGImage {
        let sky = Color(cgColor: color).resolve(in: EnvironmentValues()), inks: [Float] = [0.35, 0.7, 1]
        return DotField.paint(columns: light.columns, rows: light.rows, pixels: pixels, color: sky, levels: inks) { x, y in
            let part = Double(x + 1) / Double(light.columns), side = y != light.rows / 2
            guard !side || part > 0.6 else { return nil }
            return part > 0.75 ? (side ? 1 : 2) : part > 0.4 ? 1 : 0
        }
    }
}
