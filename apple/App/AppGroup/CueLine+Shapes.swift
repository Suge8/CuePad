import CoreGraphics
import Foundation

/// 画笔画用的几样形状（二次曲线的一笔、圆角多边形）与环露出的那截
nonisolated extension CueLine {
    /// 环上露出的那截（ringStart 起 ringArc 圈）落在这一段里的部分，换成按长度的比例。
    /// 露出的不到 cap（线宽）长时整段不画：圆头线帽会把它画成缺口边上孤零零的一个点
    static func visible(from ts: [Double], points: [CGPoint], start: Double, arc: Double, cap: Double) -> ClosedRange<Double> {
        guard arc < 1 else { return 0...1 }
        let s = fract(start / tau) * tau, end = s + arc * tau
        let shown = ts.map { t in [t, t + tau, t - tau].contains { $0 >= s && $0 <= end } }
        guard let first = shown.firstIndex(of: true), let last = shown.lastIndex(of: true) else {
            // 整段在缺口里：尾巴刚走过的收在段尾、头还没到的收在段首。都收在段首的话，尾巴走出去的下一帧是从段尾跳回段首，
            // 两帧之间渲染服务插出一小点顺着这段滑回去
            let mid = (ts[0] + ts[ts.count - 1]) / 2
            return fract((s - mid) / tau) < fract((mid - end) / tau) ? 1...1 : 0...0
        }
        var lengths = [0.0]
        for (q, r) in zip(points, points.dropFirst()) { lengths.append(lengths.last! + hypot(r.x - q.x, r.y - q.y)) }
        let total = max(lengths.last!, 1e-9), from = lengths[first], to = lengths[last]
        // 收到露出的那头：下一帧整段进了缺口时也收在这头，不滑
        guard to - from >= cap else { return total - to < from ? 1...1 : 0...0 }
        return from / total...to / total
    }

    static func fract(_ x: Double) -> Double { x - floor(x) }

    static func line(_ pts: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: pts)
        return path
    }

    /// 二次曲线的一笔（眼、眉）：长 len、转 ang 度、中间鼓出 bend；sharp 往折线靠（笑眼的尖）
    static func stick(_ len: Double, _ ang: Double, _ bend: Double, _ sharp: Double) -> [CGPoint] {
        let a = ang * .pi / 180, d = CGPoint(x: sin(a), y: cos(a)), n = CGPoint(x: cos(a), y: -sin(a))
        let mid = CGPoint(x: n.x * bend, y: n.y * bend)
        let p0 = CGPoint(x: -d.x * len / 2, y: -d.y * len / 2), p1 = CGPoint(x: d.x * len / 2, y: d.y * len / 2), c = CGPoint(x: mid.x * 2, y: mid.y * 2)
        return (0..<24).map { i in
            let u = Double(i) / 23
            let qx = (1 - u) * (1 - u) * p0.x + 2 * (1 - u) * u * c.x + u * u * p1.x
            let qy = (1 - u) * (1 - u) * p0.y + 2 * (1 - u) * u * c.y + u * u * p1.y
            let (s, e, v) = u < 0.5 ? (p0, mid, u * 2) : (mid, p1, (u - 0.5) * 2)
            return CGPoint(x: qx + (s.x + (e.x - s.x) * v - qx) * sharp, y: qy + (s.y + (e.y - s.y) * v - qy) * sharp)
        }
    }

    /// 圆角多边形：每个角按给的半径（不超过两边各一半）切成二次曲线
    static func roundPoly(_ pts: [CGPoint], _ radii: [Double]) -> CGPath {
        let path = CGMutablePath(), n = pts.count
        for i in 0..<n {
            let a = pts[(i - 1 + n) % n], c = pts[i], b = pts[(i + 1) % n]
            let v1 = CGPoint(x: a.x - c.x, y: a.y - c.y), v2 = CGPoint(x: b.x - c.x, y: b.y - c.y)
            let l1 = max(hypot(v1.x, v1.y), 1e-6), l2 = max(hypot(v2.x, v2.y), 1e-6), r = min(radii[i], l1 * 0.48, l2 * 0.48)
            let from = CGPoint(x: c.x + v1.x / l1 * r, y: c.y + v1.y / l1 * r), to = CGPoint(x: c.x + v2.x / l2 * r, y: c.y + v2.y / l2 * r)
            if i == 0 { path.move(to: from) } else { path.addLine(to: from) }
            path.addQuadCurve(to: to, control: c)
        }
        path.closeSubpath()
        return path
    }
}
