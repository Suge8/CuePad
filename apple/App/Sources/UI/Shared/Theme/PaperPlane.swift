import SwiftUI

/// 细颗粒的纸飞机：深色描边，尾翼是项目的颜色，纸跟着天的光走。多大就按多大重画，颗粒与天一样细，不拿一张图放大缩小；转向一档一档地画，转多少度颗粒都是正的。
enum PaperPlane {
    /// 一粒几点，同天的
    static func pixel(_ scale: CGFloat) -> CGFloat { SkyGPU.grain(scale) / scale }
    static let step = 0.21

    struct Face: Hashable {
        /// 飞机多宽，几粒
        let width: Int
        /// 偏离平飞几档
        let turn: Int
        let project: String
        let period: SkyPeriod

        /// `near`：离得多近，1 是 64 点宽。飞着时大小连着变，隔一截才重画一张
        init(near: Double, turn: Int, project: String, period: SkyPeriod, pixel: CGFloat) {
            (self.width, self.turn, self.project, self.period) = (PaperPlane.width(near, pixel: pixel), turn, project, period)
        }
    }

    static func width(_ near: Double, pixel: CGFloat) -> Int { Int((max(2, (near * 8).rounded()) * 8 / pixel).rounded()) }

    /// 四周留的边：描边与转过去的尖都在里面
    private static func margin(_ width: Int) -> Int { width / 5 + 4 }
    private static func side(_ width: Int) -> Int { width + 2 * margin(width) }

    /// 飞一趟要十几档大小：留着的过了这么多字节就全放掉，停着的那几架下一帧重画
    private static let most = 8 << 20
    private static var faces: [Face: CGImage] = [:]
    private static var shades: [Int: CGImage] = [:]

    static func image(_ face: Face) -> CGImage {
        if let known = faces[face] { return known }
        let image = draw(face)
        if faces.values.reduce(0, { $0 + $1.bytesPerRow * $1.height }) > most { faces = [:] }
        faces[face] = image
        return image
    }

    /// 投在云上的影子：中间密、边上稀
    static func shade(_ width: Int) -> CGImage {
        if let known = shades[width] { return known }
        let down = max(5, width / 12), color = rgb(Palette.planeShade)
        let image = grains(width: width, height: down * 2) { x, y in
            let off = pow((Double(x) + 0.5) / Double(width) * 2 - 1, 2) + pow((Double(y) + 0.5) / Double(down) - 1, 2)
            return off < 1 && DotField.noise(x, y) < (1 - off) * 1.15 ? color : nil
        }
        shades[width] = image
        return image
    }

    /// 机身多高占宽几成：影子落在它底下
    static let tall = 0.69

    private static func draw(_ face: Face) -> CGImage {
        let width = Double(face.width), side = side(face.width), angle = Double(face.turn) * step, middle = SIMD2(0.5, tall / 2)
        func place(_ x: Double, _ y: Double) -> SIMD2<Double> {
            let off = SIMD2(x, y) - middle
            return SIMD2(off.x * cos(angle) - off.y * sin(angle), off.x * sin(angle) + off.y * cos(angle)) * width + Double(side) / 2
        }
        let back = place(0, 0.25), nose = place(1, 0), root = place(0.344, 0.4375), fold = place(0.5, 0.531), wing = place(0.656, 0.6875), keel = place(0.375, 0.719)
        let left = [back, nose, root], right = [fold, nose, wing], belly = [root, nose, fold, keel]
        let crease = [root, nose, root * 0.7 + back * 0.3], heel = (back + root) / 2
        let paper = Palette.planePaper(face.period).map(rgb), tail = Palette.planeTail(face.project).map(rgb)
        let (lit, half, dim, seam, deep, line) = (paper[0], paper[1], paper[2], paper[3], paper[4], paper[5]), white = SIMD4<Double>(repeating: 1)

        /// 顺着机身从尾到头换颜色，交界处隔粒掺
        func band(_ point: SIMD2<Double>, from start: SIMD2<Double>, _ colors: [SIMD4<Double>], at stops: [Double], blend: Double, _ x: Int, _ y: Int) -> SIMD4<Double> {
            let along = nose - start, part = ((point - start) * along).sum() / (along * along).sum() + (0.5 - DotField.noise(x, y)) * blend
            let color = colors[stops.lastIndex { part > $0 }.map { $0 + 1 } ?? 0], by = DotField.noise(x, y + 31) * 0.16
            return color * (1 - by) + (DotField.noise(x + 7, y) > 0.5 ? white : deep) * by
        }
        func fill(_ x: Int, _ y: Int) -> SIMD4<Double>? {
            let point = SIMD2(Double(x) + 0.5, Double(y) + 0.5)
            if holds(left, point) { return band(point, from: heel, tail + [holds(crease, point) ? half : lit], at: [0.07, 0.19, 0.29], blend: 0.15, x, y) }
            if holds(right, point) { return band(point, from: wing, [dim, half, lit], at: [0.33, 0.70], blend: 0.24, x, y) }
            if holds(belly, point) { return band(point, from: keel, [deep, seam], at: [0.36], blend: 0.24, x, y) }
            return nil
        }
        let cells = (0..<side * side).map { fill($0 % side, $0 / side) }
        func filled(_ x: Int, _ y: Int) -> Bool { (0..<side).contains(x) && (0..<side).contains(y) && cells[y * side + x] != nil }
        return grains(width: side, height: side) { x, y in
            cells[y * side + x] ?? (filled(x, y + 1) || filled(x, y - 1) || filled(x + 1, y) || filled(x - 1, y) ? line : nil)
        }
    }

    private static func rgb(_ color: Color) -> SIMD4<Double> {
        let parts = color.resolve(in: EnvironmentValues())
        return SIMD4(Double(parts.red), Double(parts.green), Double(parts.blue), Double(parts.opacity))
    }

    private static func grains(width: Int, height: Int, _ color: (Int, Int) -> SIMD4<Double>?) -> CGImage {
        var bytes = Data(count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                guard let color = color(x, y) else { continue }
                let at = (y * width + x) * 4
                for part in 0..<3 { bytes[at + part] = UInt8((min(max(color[part], 0), 1) * color.w * 255).rounded()) }
                bytes[at + 3] = UInt8((color.w * 255).rounded())
            }
        }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: CGDataProvider(data: bytes as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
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
