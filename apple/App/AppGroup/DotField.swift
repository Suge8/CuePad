import CueStore
import SwiftUI

/// 会话状态的网点小样有哪几种样子。颜色不在这里（App 里取 `SessionShown.tint`，小组件里随那一行字）：同一种样子可以是几种颜色。
nonisolated enum DotLook: Hashable, Sendable {
    /// 在做：一道斜带扫过，整列的行连成一道往下走的浪
    case tide
    /// 等你回答：同拍呼吸
    case breath
    /// 出错、停在半路：颗粒，不动
    case grain
    /// 有新回复：全亮的一颗，不动
    case lit
    /// 没有事在进行：匀的一颗，不动
    case still
    /// Mac 没开、不知道：中间熄灭，只剩一圈边（靠形状认：整片熄灭在浅底上看不见）
    case dark
}

nonisolated extension SessionShown.Status {
    var look: DotLook {
        switch self {
        case .working, .cueAsking, .delivery(.preparing), .delivery(.inTransit), .delivery(.delivered): .tide
        case .asking: .breath
        case .failed, .delivery(.failed), .interrupted: .grain
        case .unread, .awaitsReply: .lit
        case .idle, .resting, .fresh, .ended: .still
        case .unknown, .offline: .dark
        }
    }
}

nonisolated extension SessionShown {
    /// 在干活、却没了动静的停住不动：动着的小样说的是"在走"。
    var look: DotLook { quietSince == nil ? status.look : .still }
}

nonisolated extension DotLook {
    /// 一圈走多久、分几帧、不动时停在哪一帧
    var cycle: (period: Double, frames: Int, rest: Int) {
        switch self {
        case .tide: (2.4, 48, 14)
        case .breath: (3.6, 54, 27)
        case .grain, .lit, .still, .dark: (0, 1, 0)
        }
    }
}

/// 网点小样的画法，App 与小组件同一份：一颗小样是一块圆形的点阵屏，一格 2 点，轮廓里每一格都有一颗点。
/// 每颗点的亮度先算成连续的值（中心亮、往边上暗，像一颗发光的球 × 这一刻的节奏），再按 `Halftone` 那张抖动表量化成三档（灭、半亮、全亮）。
/// App 里动的是 `DotLayer`，小组件画静止的一帧（`DotStill`）。
nonisolated enum DotField {
    static let cell: CGFloat = 2
    private static let fewest = 5
    private static let levels: [Float] = [0.12, 0.5, 1]

    static func cells(in side: CGFloat) -> Int { max(fewest, Int(side / cell)) }

    /// 几帧横着排成一条。
    static func strip(_ look: DotLook, color: Color.Resolved, cells n: Int, pixels: Int, frames: Range<Int>) -> CGImage {
        let center = Double(n - 1) / 2, cycle = look.cycle
        return paint(columns: n * frames.count, rows: n, pixels: pixels, color: color, levels: levels) { column, y in
            let x = column % n, dx = Double(x) - center, dy = Double(y) - center, r2 = (dx * dx + dy * dy) * 4 / Double(n * n)
            guard r2 <= 1 else { return nil }
            let glow = 1.25 - 0.5 * r2
            return level(glow * pulse(look, x: x, y: y, glow: glow, cells: n, at: Double(frames.lowerBound + column / n) / Double(cycle.frames)), x, y)
        }
    }

    /// 连续的亮度（0 到 1）量化成三档里的哪一档
    static func level(_ light: Double, _ x: Int, _ y: Int) -> Int { min(Int(light * 2 + Halftone.bayer(x, y)), 2) }

    /// 一种颜色、几档浓淡：`level` 说这一格是哪一档，nil 不画。
    static func paint(columns: Int, rows: Int, pixels: Int, color: Color.Resolved, levels: [Float], level: (Int, Int) -> Int?) -> CGImage {
        paint(columns: columns, rows: rows, pixels: pixels, inks: levels.map { ink(color, $0) }, ink: level)
    }

    static func ink(_ color: Color.Resolved, _ level: Float = 1) -> UInt32 {
        let alpha = color.opacity * level
        return [alpha, color.red * alpha, color.green * alpha, color.blue * alpha].reduce(UInt32(0)) { $0 << 8 | UInt32(max(0, min($1, 1)) * 255 + 0.5) }
    }

    /// 一格 `pixels` 个像素里点占哪几个：四分之三，留缝才读得出是一颗颗的点。
    static func dot(_ pixels: Int) -> Range<Int> {
        let gap = max(1, (pixels + 2) / 4), inset = gap / 2
        return inset..<inset + max(1, pixels - gap)
    }

    /// 按格画点：`ink` 说这一格用哪一种墨（`DotField.ink`），nil 不画。`pixels` 是一格几个像素。
    static func paint(columns: Int, rows: Int, pixels: Int, inks: [UInt32], ink: (Int, Int) -> Int?) -> CGImage {
        let stride = columns * pixels
        let dot = dot(pixels)
        let context = CGContext(
            data: nil, width: stride, height: rows * pixels, bitsPerComponent: 8, bytesPerRow: stride * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        var inks = inks
        let bytes = context.data!
        for y in 0..<rows {
            for x in 0..<columns {
                guard let ink = ink(x, y) else { continue }
                let corner = (y * pixels + dot.lowerBound) * stride + x * pixels + dot.lowerBound
                for row in 0..<dot.count { memset_pattern4(bytes + (corner + row * stride) * 4, &inks[ink], dot.count * 4) }
            }
        }
        return context.makeImage()!
    }

    /// 这一格此刻亮到几成
    private static func pulse(_ look: DotLook, x: Int, y: Int, glow: Double, cells n: Int, at t: Double) -> Double {
        switch look {
        case .tide:
            let along = Double(x + n - 1 - y) / Double(2 * (n - 1)), wave = 0.5 + 0.5 * cos(2 * .pi * (along * 0.6 - t))
            return 0.35 + 0.85 * wave * wave * wave * wave
        case .breath: return 0.7 - 0.4 * cos(2 * .pi * t)
        case .grain: return 0.3 + 0.9 * noise(x, y)
        case .lit: return 1
        case .still: return 0.36
        case .dark: return glow < 0.975 ? 0.5 / glow : 0
        }
    }

    static func noise(_ x: Int, _ y: Int) -> Double {
        let v = sin(Double(x) * 12.9898 + Double(y) * 78.233 + 264.033) * 43758.5453
        return v - v.rounded(.down)
    }
}

/// 静止的一帧，着这一处的前景色：小组件与灵动岛放不了循环动画。
struct DotStill: View {
    let look: DotLook
    let side: CGFloat
    @Environment(\.displayScale) private var scale

    /// 按模板画，只用它的浓淡
    private static let any = Color.Resolved(red: 0, green: 0, blue: 0)

    var body: some View {
        let rest = look.cycle.rest
        Image(decorative: DotField.strip(look, color: Self.any, cells: DotField.cells(in: side), pixels: Int(DotField.cell * scale), frames: rest..<rest + 1), scale: scale)
            .renderingMode(.template).interpolation(.none)
            .frame(width: side, height: side)
    }
}
