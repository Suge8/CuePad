import CoreGraphics

/// 网点取舍的唯一一张 8×8 有序抖动阈值表（按位交错算出来），App 与小组件同一份。状态小样（`DotField`）、出字显影、飞着的气泡、开门的光查 `bayer`；
/// 着色器（思考档位 `ThinkingShaders`）由调用方把 `table` 传进去，着色器里不另写一份。
nonisolated enum Halftone {
    static let table: [Float] = (0..<64).map { i in
        let x = (i & 7) ^ (i >> 3), y = i >> 3
        var v = 0
        for b in 0..<3 { v |= ((x >> b) & 1) << (5 - 2 * b) | ((y >> b) & 1) << (4 - 2 * b) }
        return (Float(v) + 0.5) / 64
    }

    /// 一格多大（点）
    static let grid: CGFloat = 2

    static func cell(scale: CGFloat) -> CGFloat { grid * 2 / scale }

    static func bayer(_ x: Int, _ y: Int) -> Double { Double(table[(y & 7) * 8 + (x & 7)]) }
}
