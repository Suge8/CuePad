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
        return (0...24).map { i in
            let u = Double(i) / 24
            let qx = (1 - u) * (1 - u) * p0.x + 2 * (1 - u) * u * c.x + u * u * p1.x
            let qy = (1 - u) * (1 - u) * p0.y + 2 * (1 - u) * u * c.y + u * u * p1.y
            let (s, e, v) = u < 0.5 ? (p0, mid, u * 2) : (mid, p1, (u - 0.5) * 2)
            return CGPoint(x: qx + (s.x + (e.x - s.x) * v - qx) * sharp, y: qy + (s.y + (e.y - s.y) * v - qy) * sharp)
        }
    }

    /// 一笔画成实心的形（眼、眉、小记号）：沿 pts 走，粗细按 widths（与 pts 一一对应），两头圆。
    /// 几笔叠进同一条路径，填色按非零规则合成一块（每笔的轮廓同一个绕向）。点数一定时路径的点数也一定：逐帧的路径能插值
    @discardableResult static func brush(_ pts: [CGPoint], _ widths: [Double], into path: CGMutablePath = CGMutablePath()) -> CGMutablePath {
        let n = pts.count
        func normal(_ i: Int) -> CGPoint {
            let a = pts[max(0, i - 1)], b = pts[min(n - 1, i + 1)]
            let l = max(hypot(b.x - a.x, b.y - a.y), 1e-9)
            return CGPoint(x: -(b.y - a.y) / l, y: (b.x - a.x) / l)
        }
        func side(_ i: Int, _ k: Double) -> CGPoint {
            let v = normal(i)
            return CGPoint(x: pts[i].x + v.x * widths[i] / 2 * k, y: pts[i].y + v.y * widths[i] / 2 * k)
        }
        func cap(_ i: Int, from k: Double) {
            let v = normal(i), r = widths[i] / 2, a0 = atan2(v.y * k, v.x * k)
            for j in 1...8 {
                let a = a0 - Double.pi * Double(j) / 8
                path.addLine(to: CGPoint(x: pts[i].x + cos(a) * r, y: pts[i].y + sin(a) * r))
            }
        }
        path.move(to: side(0, 1))
        for i in 1..<n { path.addLine(to: side(i, 1)) }
        cap(n - 1, from: 1)
        for i in (0..<n - 1).reversed() { path.addLine(to: side(i, -1)) }
        cap(0, from: -1)
        path.closeSubpath()
        return path
    }

    /// 两头收细的一笔（眉、声波）：从一头的 ends 倍粗到中间的 width、再收回去；从中间分成两半各画一笔，弯得急的地方轮廓不打结
    static func taper(_ pts: [CGPoint], width: Double, ends: Double) -> CGMutablePath {
        let half = pts.count / 2, path = CGMutablePath()
        for arm in [Array(pts[...half]), Array(pts[half...].reversed())] {
            let widths = arm.indices.map { width * (ends + (1 - ends) * sin(Double($0) / Double(arm.count - 1) * .pi / 2)) }
            brush(arm, widths, into: path)
        }
        return path
    }

    /// 圆角多边形：每个角按给的半径（不超过两边各一半）切成二次曲线
    static func roundPoly(_ pts: [CGPoint], _ radii: [Double]) -> CGPath {
        let path = CGMutablePath()
        for (i, corner) in corners(pts, radii).enumerated() {
            if i == 0 { path.move(to: corner.from) } else { path.addLine(to: corner.from) }
            path.addQuadCurve(to: corner.to, control: corner.at)
        }
        path.closeSubpath()
        return path
    }

    /// 圆角多边形沿 shift 挪开后、原来那块露出的月牙（卡片右下加厚的那道边）。
    /// 轮廓按角取样，背对 shift 的那面往里收进 shift 在法线上的那段，其余几处厚度为零：点数一定，逐帧的路径能插值
    static func lip(_ pts: [CGPoint], _ radii: [Double], shift: CGPoint) -> CGPath {
        let outline = corners(pts, radii).flatMap { c in
            (0...6).map { j -> CGPoint in
                let u = Double(j) / 6
                return CGPoint(x: (1 - u) * (1 - u) * c.from.x + 2 * (1 - u) * u * c.at.x + u * u * c.to.x,
                               y: (1 - u) * (1 - u) * c.from.y + 2 * (1 - u) * u * c.at.y + u * u * c.to.y)
            }
        }
        let n = outline.count, center = CGPoint(x: outline.map(\.x).reduce(0, +) / Double(n), y: outline.map(\.y).reduce(0, +) / Double(n))
        let inner = outline.indices.map { i -> CGPoint in
            let a = outline[(i + n - 1) % n], b = outline[(i + 1) % n], p = outline[i]
            let l = max(hypot(b.x - a.x, b.y - a.y), 1e-9)
            var normal = CGPoint(x: (b.y - a.y) / l, y: -(b.x - a.x) / l)
            if normal.x * (p.x - center.x) + normal.y * (p.y - center.y) < 0 { normal = CGPoint(x: -normal.x, y: -normal.y) }
            let depth = max(0, -(normal.x * shift.x + normal.y * shift.y))
            return CGPoint(x: p.x - normal.x * depth, y: p.y - normal.y * depth)
        }
        let path = CGMutablePath()
        path.addLines(between: outline)
        path.closeSubpath()
        path.addLines(between: inner.reversed())
        path.closeSubpath()
        return path
    }

    private static func corners(_ pts: [CGPoint], _ radii: [Double]) -> [(from: CGPoint, at: CGPoint, to: CGPoint)] {
        let n = pts.count
        return (0..<n).map { i in
            let a = pts[(i - 1 + n) % n], c = pts[i], b = pts[(i + 1) % n]
            let v1 = CGPoint(x: a.x - c.x, y: a.y - c.y), v2 = CGPoint(x: b.x - c.x, y: b.y - c.y)
            let l1 = max(hypot(v1.x, v1.y), 1e-6), l2 = max(hypot(v2.x, v2.y), 1e-6), r = min(radii[i], l1 * 0.48, l2 * 0.48)
            return (CGPoint(x: c.x + v1.x / l1 * r, y: c.y + v1.y / l1 * r), c, CGPoint(x: c.x + v2.x / l2 * r, y: c.y + v2.y / l2 * r))
        }
    }

    /// 环上一长一短两道高光，压在环上走：转到身后的那截画在身子后面。点数一定，逐帧的路径能插值
    static func shine(_ b: Params, rx: Double, ry: Double, width: Double) -> (back: [Piece], front: [Piece]) {
        func dash(_ id: String, _ from: Double, _ to: Double, front: Bool) -> Piece {
            let ts = (0...10).map { b[.ringShineAt] + from + (to - from) * Double($0) / 10 }
            let shown = ts.filter { (sin($0) >= 0) == front }, held = shown.first.map { first in ts.map { (sin($0) >= 0) == front ? $0 : abs($0 - first) < abs($0 - shown.last!) ? first : shown.last! } } ?? ts
            return Piece(id: id, chain: [.ring, .ringScale], path: line(held.map { CGPoint(x: rx * cos($0), y: ry * sin($0) - width * 0.16) }), fill: nil,
                         strokes: [Stroke(paint: .shine, width: shown.count > 1 ? width * 0.3 : 0)])
        }
        return ([dash("shine0b", 0, 0.16 * .pi, front: false), dash("shine1b", 0.21 * .pi, 0.24 * .pi, front: false)],
                [dash("shine0f", 0, 0.16 * .pi, front: true), dash("shine1f", 0.21 * .pi, 0.24 * .pi, front: true)])
    }
}
