import SwiftUI

/// 粗像素的纸飞机：深色描边，尾翼是项目的颜色，纸跟着天的光走。大小各有一套点位，斜边都落在整齐的台阶上，不拿大的缩成小的；转向按一档一档重新落点，转多少度都是齐的。
enum PaperPlane {
    /// 一个像素几点
    static let pixel: CGFloat = 2

    /// 一套点位（像素）：翼尾、机头、翼根、折缝、右翼、龙骨
    struct Cut {
        let width: Double
        let tail, nose, root, fold, wing, keel: SIMD2<Double>
    }

    static let cuts = [
        Cut(width: 32, tail: [0, 8], nose: [32, 0], root: [11, 14], fold: [16, 17], wing: [21, 22], keel: [12, 23]),
        Cut(width: 24, tail: [0, 6], nose: [24, 0], root: [8, 10], fold: [12, 12], wing: [16, 16], keel: [9, 17]),
        Cut(width: 16, tail: [0, 4], nose: [16, 0], root: [6, 7], fold: [8, 8], wing: [11, 11], keel: [6, 11.5]),
        Cut(width: 11, tail: [0, 3], nose: [11, 0], root: [4, 5], fold: [5, 6], wing: [7, 8], keel: [4, 8]),
    ]

    /// 离得多近（最近是 1）用哪一套
    static func cut(_ near: Double) -> Int { near > 0.88 ? 0 : near > 0.6 ? 1 : near > 0.42 ? 2 : 3 }

    private struct Key: Hashable {
        let cut, turn: Int
        let project: String
        let period: SkyPeriod
    }

    private static var drawn: [Key: CGImage] = [:]

    /// `turn` 是偏离平飞几档
    static func image(cut: Int, turn: Int, project: String, period: SkyPeriod) -> CGImage {
        let key = Key(cut: cut, turn: turn, project: project, period: period)
        if let image = drawn[key] { return image }
        let image = draw(cuts[cut], turn: turn, tail: Palette.planeTail(project), paper: Palette.planePaper(period))
        drawn[key] = image
        return image
    }

    static let step = 0.21
    /// 图比飞机四周多出来的一截
    static let margin = 3.0

    static func side(_ cut: Int) -> Int { Int(cuts[cut].width) + 8 }

    /// 飞机的中心在图里的哪
    static func center(_ cut: Int) -> SIMD2<Double> {
        let cut = cuts[cut]
        return [cut.width / 2 + margin, cut.wing.y / 2 + margin + (cut.width * 0.18).rounded()]
    }

    private static func draw(_ cut: Cut, turn: Int, tail: [Color], paper: [Color]) -> CGImage {
        let side = Int(cut.width) + 8, big = cut.width > 12, angle = Double(turn) * step
        let middle = SIMD2(cut.width / 2, cut.wing.y / 2)
        func place(_ point: SIMD2<Double>) -> SIMD2<Double> {
            let off = point - middle
            return SIMD2(off.x * cos(angle) - off.y * sin(angle), off.x * sin(angle) + off.y * cos(angle)) + middle + SIMD2(margin, margin + cut.width * 0.18)
        }
        let back = place(cut.tail), nose = place(cut.nose), root = place(cut.root), fold = place(cut.fold), wing = place(cut.wing), keel = place(cut.keel)
        let left = [back, nose, root], right = [fold, nose, wing], belly = [root, nose, fold, keel]
        let crease = [root, nose, root * 0.7 + back * 0.3], heel = (back + root) / 2
        let (lit, half, dim, seam, deep, line) = (paper[0], paper[1], paper[2], paper[3], paper[4], paper[5])

        /// 顺着机身从尾到头换颜色，交界处隔点掺
        func band(_ point: SIMD2<Double>, from start: SIMD2<Double>, _ colors: [Color], at stops: [Double], blend: Double, _ x: Int, _ y: Int) -> Color {
            let along = nose - start, part = ((point - start) * along).sum() / (along * along).sum()
            let mix = big ? (Double([[0, 2], [3, 1]][y & 1][x & 1]) / 4 + 0.125 - 0.5) * blend : 0
            return colors[stops.lastIndex { part > $0 + mix }.map { $0 + 1 } ?? 0]
        }
        var cells = [Color?](repeating: nil, count: side * side)
        for y in 0..<side {
            for x in 0..<side {
                let point = SIMD2(Double(x) + 0.5, Double(y) + 0.5)
                if holds(left, point) {
                    cells[y * side + x] = band(point, from: heel, tail + [big && holds(crease, point) ? half : lit], at: [0.07, 0.19, 0.29], blend: 0.09, x, y)
                } else if holds(right, point) {
                    cells[y * side + x] = band(point, from: wing, [dim, half, lit], at: [0.33, 0.70], blend: 0.14, x, y)
                } else if holds(belly, point) {
                    cells[y * side + x] = band(point, from: keel, [deep, seam], at: [0.36], blend: 0.14, x, y)
                }
            }
        }
        func filled(_ x: Int, _ y: Int) -> Bool { (0..<side).contains(x) && (0..<side).contains(y) && cells[y * side + x] != nil }
        let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for y in 0..<side {
            for x in 0..<side {
                guard let color = cells[y * side + x] ?? (filled(x, y + 1) || filled(x, y - 1) || filled(x + 1, y) || filled(x - 1, y) ? line : nil) else { continue }
                context.setFillColor(color.resolve(in: EnvironmentValues()).cgColor)
                context.fill(CGRect(x: x, y: side - 1 - y, width: 1, height: 1))
            }
        }
        return context.makeImage()!
    }

    private static func holds(_ shape: [SIMD2<Double>], _ point: SIMD2<Double>) -> Bool {
        var inside = false, last = shape[shape.count - 1]
        for corner in shape {
            if (corner.y > point.y) != (last.y > point.y), point.x < (last.x - corner.x) * (point.y - corner.y) / (last.y - corner.y) + corner.x { inside.toggle() }
            last = corner
        }
        return inside
    }
}
