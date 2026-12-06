import CoreGraphics
import Foundation

/// 一刻的参数画成一组笔画。每笔挂在一串框（`Frame`）里：框的摆法（`Placement`：位置、转角、缩放、仿射、不透明度）随参数变，
/// 笔画大多只按这一拍静止时的参数（base）画；动起来的那只按时间采样各框的摆法（`CueLineRigView`），
/// 形状不用重画，呼吸时身体的线跟着框缩放变粗细，在 ±10% 上下。真变形状的几笔按此刻的参数画（腿伸缩、眉毛弯度、环半径变得多时），
/// 会动的那只把它们烘成逐帧的路径。
nonisolated extension CueLine {
    enum Frame: Hashable, Sendable {
        /// 身体：以底边中点为原点、转角；scale 是呼吸、挤压（相对静止时）
        case figure, figureScale
        case ear, eye(Int), brow, burst(Int)
        /// 腿以脚为原点，手以肩、肘为原点，不随身体转
        case leg(Int), shoulder(Int), forearm(Int)
        /// 环：以环心为原点、转角；scale 是两个半径相对静止时；hang 是出错时吊着的那半截
        case ring, ringScale, hang, echo(Int)
        case wave(Int), zee(Int)
    }

    struct Placement: Equatable, Sendable {
        var position = CGPoint.zero
        var rotation = 0.0
        var scale = CGSize(width: 1, height: 1)
        var matrix = CGAffineTransform.identity
        var opacity = 1.0

        /// 先仿射、再缩放、再转、再挪到 position（与 `CueLineRigView` 每框一层的算法一样）
        var transform: CGAffineTransform {
            matrix
                .concatenating(CGAffineTransform(scaleX: scale.width, y: scale.height))
                .concatenating(CGAffineTransform(rotationAngle: rotation))
                .concatenating(CGAffineTransform(translationX: position.x, y: position.y))
        }
    }

    enum Paint: Sendable { case ink, paper, flap, ring, echo }

    struct Stroke: Sendable {
        let paint: Paint
        let width: Double
    }

    struct Piece {
        let id: String
        let chain: [Frame]
        let path: CGPath
        var fill: Paint?
        var strokes: [Stroke]
        /// 环的一段：各点在环上的参数（换色、在想的渐变按它取色），露出的那截（按长度的比例，`strokeStart`、`strokeEnd`）
        var ring: [Double]?
        var trim = 0.0...1.0
    }

    struct Drawing {
        var pieces: [Piece]
        var places: [Frame: Placement]

        func transform(_ chain: [Frame]) -> CGAffineTransform {
            chain.reversed().reduce(.identity) { $0.concatenating(places[$1]?.transform ?? .identity) }
        }

        func opacity(_ chain: [Frame]) -> Double {
            chain.reduce(1.0) { $0 * (places[$1]?.opacity ?? 1) }
        }
    }

    private static let (cardW, cardH, fold, corner, x0, y0) = (62.0, 62.0, 22.0, 13.0, 50.0, 84.0)
    private static let breaks = (0.6 * Double.pi, 1.35 * Double.pi)

    /// p 是这一刻，base 是这一拍静止时（形状按它画）。bakedRing：环的两个半径按 p 画进形状（变化超过 ±10% 时，`CueLineRigView` 把这几笔烘成逐帧的路径）
    static func drawing(_ p: Params, base b: Params, tier: Tier, bakedRing: Bool = false) -> Drawing {
        var pieces: [Piece] = [], places: [Frame: Placement] = [:]
        let w = tier.width, casing = tier.casing, fine = tier.fine, full = tier.full
        let hw = cardW / 2
        // 身体里的点 → 身体框（底边中点为原点、不含转角）：按静止时的缩放、斜切；动起来的缩放在 figureScale
        let shear = tan(b[.skew] * .pi / 180)
        func local(_ q: CGPoint) -> CGPoint { CGPoint(x: q.x * b[.sx] - q.y * b[.sy] * shear, y: q.y * b[.sy]) }
        func canvas(_ q: CGPoint, _ p: Params) -> CGPoint {
            let s = tan(p[.skew] * .pi / 180), a = p[.rot] * .pi / 180
            let u = q.x * p[.sx] - q.y * p[.sy] * s, v = q.y * p[.sy]
            return CGPoint(x: x0 + p[.tx] + u * cos(a) - v * sin(a), y: y0 + p[.ty] + u * sin(a) + v * cos(a))
        }
        places[.figure] = Placement(position: CGPoint(x: x0 + p[.tx], y: y0 + p[.ty]), rotation: p[.rot] * .pi / 180)
        places[.figureScale] = Placement(scale: CGSize(width: p[.sx] / b[.sx], height: p[.sy] / b[.sy]))
        let body: [Frame] = [.figure, .figureScale]

        // 卡片与耳朵
        let a = CGPoint(x: hw - fold, y: -cardH), bb = CGPoint(x: hw, y: -cardH + fold), tip = CGPoint(x: hw, y: -cardH)
        let mid = CGPoint(x: (a.x + bb.x) / 2, y: (a.y + bb.y) / 2)
        func apex(_ p: Params, clampTo sign: Double? = nil) -> CGPoint {
            let t = p[.earTwist] * .pi / 180, v = CGPoint(x: tip.x - mid.x, y: tip.y - mid.y)
            let r = CGPoint(x: v.x * cos(t) - v.y * sin(t), y: v.x * sin(t) + v.y * cos(t))
            // 折着的耳朵动起来不翻成竖着的（翻过去画法不同，只在换拍时）：earLift 不过零
            let k = sign.map { $0 < 0 ? min(p[.earLift], 0.04 * $0) : max(p[.earLift], 0.04 * $0) } ?? p[.earLift]
            return CGPoint(x: mid.x + k * r.x, y: mid.y + k * r.y)
        }
        let cardPath = roundPoly([CGPoint(x: -hw, y: 0), CGPoint(x: -hw, y: -cardH), a, bb, CGPoint(x: hw, y: 0)].map(local), [corner, corner, 2.5, 2.5, corner])
        let earMid = local(mid)
        func relative(_ q: CGPoint) -> CGPoint { CGPoint(x: local(q).x - earMid.x, y: local(q).y - earMid.y) }
        let earPath = roundPoly([a, apex(b), bb].map(relative), [1, 2.5, 1])
        let up = b[.earLift] > 0
        do {
            // 耳朵的摆法：A、B 不动，尖从静止时的位置挪到此刻的位置（身体框里的仿射）
            let e1 = relative(bb), e2 = relative(apex(b)), now = relative(apex(p, clampTo: b[.earLift]))
            let from = CGAffineTransform(a: e1.x, b: e1.y, c: e2.x, d: e2.y, tx: 0, ty: 0)
            let to = CGAffineTransform(a: e1.x, b: e1.y, c: now.x, d: now.y, tx: 0, ty: 0)
            places[.ear] = Placement(position: earMid, matrix: from.inverted().concatenating(to))
        }

        // 身后：腿、手（画在画布的轴上，不随身体转）
        var back: [(Piece, Double)] = []
        if full > 0, b[.leg] > 0.02 {
            for (i, side) in [-1.0, 1].enumerated() {
                func foot(_ p: Params) -> (CGPoint, Double) {
                    let s0 = canvas(CGPoint(x: side * p[.legGap], y: -4), p)
                    let len = (p[.legLength] + 4) * p[.leg] - (side < 0 ? p[.legLiftL] : p[.legLiftR])
                    return (CGPoint(x: s0.x + side * p[.legSplay], y: s0.y + len), len)
                }
                // 小头像不烘路径：腿按静止时的长短画，伸缩靠竖着缩放
                let (at, len) = foot(p), drawn = tier.rigid ? b : p, length = foot(drawn).1
                places[.leg(i)] = Placement(position: at, scale: CGSize(width: 1, height: len / max(length, 1e-6)))
                back.append((Piece(id: "leg\(i)", chain: [.leg(i)], path: line([CGPoint(x: -side * drawn[.legSplay], y: -length), .zero]), strokes: []), w))
            }
        }
        if full > 0 {
            for (i, (on, ang, fore, side)) in [(Params.Key.armL, Params.Key.armLAngle, Params.Key.armLForearm, -1.0), (.armR, .armRAngle, .armRForearm, 1)].enumerated()
            where b[on] >= 0.02 {
                let length = b[.armLength] * b[on]
                places[.shoulder(i)] = Placement(position: canvas(CGPoint(x: side * (hw - 4), y: -40), p), rotation: -p[ang] * .pi / 180)
                places[.forearm(i)] = Placement(position: CGPoint(x: length + 4, y: 0), rotation: -(p[fore] - p[ang]) * .pi / 180)
                back.append((Piece(id: "arm\(i)", chain: [.shoulder(i)], path: line([.zero, CGPoint(x: length + 4, y: 0)]), strokes: []), fine))
                back.append((Piece(id: "fore\(i)", chain: [.shoulder(i), .forearm(i)], path: line([.zero, CGPoint(x: length, y: 0)]), strokes: []), fine))
                back.append((Piece(id: "hand\(i)", chain: [.shoulder(i), .forearm(i)], path: line([CGPoint(x: length, y: 0), CGPoint(x: length, y: 0)]),
                                   strokes: []), fine * 1.9))
            }
        }

        // 环：按环上的参数切成几段（前中点、前后分界、出错的两个断口），前半段压在身体前面
        let shape = bakedRing ? p : b
        let rx = shape[.ringRadiusX], ry = shape[.ringRadiusY]
        places[.ring] = Placement(position: CGPoint(x: p[.ringX] + p[.tx] * p[.ringFollow], y: p[.ringY] + p[.ty] * p[.ringFollow]), rotation: p[.ringTilt] * .pi / 180)
        places[.ringScale] = Placement(scale: bakedRing ? CGSize(width: 1, height: 1) : CGSize(width: p[.ringRadiusX] / rx, height: p[.ringRadiusY] / ry))
        let gap = b[.ringBreak], hanging = b[.ringHang] != 0
        let hinge: CGPoint = {
            let t = breaks.1 - gap
            return CGPoint(x: rx * cos(t) - 3, y: ry * sin(t) + 12)
        }()
        places[.hang] = Placement(position: hinge, rotation: (p[.ringHang] - b[.ringHang]) * .pi / 180)
        func ellipse(_ t: Double, _ scale: Double = 1) -> CGPoint { CGPoint(x: rx * scale * cos(t), y: ry * scale * sin(t)) }
        func hung(_ t: Double) -> CGPoint {
            let q = ellipse(t), h = CGPoint(x: hinge.x + 3, y: hinge.y - 12), r = b[.ringHang] * .pi / 180
            let d = CGPoint(x: q.x - h.x, y: q.y - h.y)
            return CGPoint(x: d.x * cos(r) - d.y * sin(r) + h.x - 3 - hinge.x, y: d.x * sin(r) + d.y * cos(r) + h.y + 12 - hinge.y)
        }
        let cuts: [(Double, Double, Bool)] = [(0, .pi / 2, false), (.pi / 2, breaks.0 - gap, false), (breaks.0 + gap, .pi, hanging),
                                              (.pi, breaks.1 - gap, hanging), (breaks.1 + gap, 1.5 * .pi, false), (1.5 * .pi, 2 * .pi, false)]
        var ringBack: [Piece] = [], ringFront: [Piece] = []
        for (n, (from, to, hangs)) in cuts.enumerated() where to - from > 1e-6 {
            let count = max(3, Int(ceil((to - from) / (tau / 120))) + 1)
            let ts = (0..<count).map { from + (to - from) * Double($0) / Double(count - 1) }
            let pts = ts.map { hangs ? hung($0) : ellipse($0) }
            var piece = Piece(id: "ring\(n)", chain: hangs ? [.ring, .ringScale, .hang] : [.ring, .ringScale], path: line(pts), strokes: [], ring: ts)
            piece.trim = visible(from: ts, points: pts, start: p[.ringStart], arc: p[.ringArc], cap: w)
            if sin((from + to) / 2) > 0 { ringFront.append(piece) } else { ringBack.append(piece) }
        }

        // 回波（等你）：整圈的环往外荡开，在最后面
        if b[.echo] > 0.02 {
            for i in 0..<2 {
                func phase(_ p: Params) -> Double { fract(p[.echoPhase] + Double(i) / 2) }
                let u = phase(p), u0 = phase(b), grown = (1 + 0.5 * u) / (1 + 0.5 * u0)
                places[.echo(i)] = Placement(scale: CGSize(width: grown, height: grown), opacity: (1 - u) * 0.9 * p[.echo])
                let pts = (0...120).map { ellipse(Double($0) / 120 * tau, 1 + 0.5 * u0) }
                let path = CGMutablePath()
                path.addLines(between: pts)
                path.closeSubpath()
                pieces.append(Piece(id: "echo\(i)", chain: [.ring, .echo(i)], path: path, strokes: [Stroke(paint: .echo, width: w * (1 - 0.55 * u) / grown)]))
            }
        }
        let casingOf = { (width: Double) in Stroke(paint: .paper, width: width + 2 * casing) }
        for (piece, width) in back { pieces.append(with(piece, "c-", strokes: [casingOf(width)])) }
        for piece in ringBack { pieces.append(with(piece, "c-", strokes: [casingOf(w)])) }
        for (piece, width) in back { pieces.append(with(piece, "", strokes: [Stroke(paint: .ink, width: width)])) }
        for piece in ringBack { pieces.append(with(piece, "", strokes: [Stroke(paint: .ring, width: w)])) }

        // 卡片与耳朵的贴边，再卡片、耳朵
        pieces.append(Piece(id: "c-card", chain: body, path: cardPath, fill: .paper, strokes: [Stroke(paint: .paper, width: w + 2 * casing)]))
        if up { pieces.append(Piece(id: "c-ear", chain: body + [.ear], path: earPath, fill: .paper, strokes: [casingOf(w)])) }
        pieces.append(Piece(id: "card", chain: body, path: cardPath, fill: .paper, strokes: [Stroke(paint: .ink, width: w)]))
        if up {
            pieces.append(Piece(id: "ear", chain: body + [.ear], path: earPath, fill: .paper, strokes: [Stroke(paint: .ink, width: w)]))
            pieces.append(Piece(id: "chord", chain: body + [.ear], path: line([relative(a), relative(bb)]), strokes: [Stroke(paint: .ink, width: w)]))
        } else {
            pieces.append(Piece(id: "flap", chain: body + [.ear], path: earPath, fill: .flap, strokes: []))
            pieces.append(Piece(id: "fold", chain: body + [.ear], path: line([a, apex(b), bb].map(relative)), strokes: [Stroke(paint: .ink, width: fine)]))
        }

        // 脸：眼睛按此刻的眼形相对静止时缩放（眨眼），位置随视线；眉毛转着、挪着
        func stickExtent(_ p: Params) -> Double {
            let pts = stick(p[.eyeLength], p[.eyeAngle], p[.eyeBend], p[.eyeSharp])
            return (pts.map(\.y).max()! - pts.map(\.y).min()!) + tier.eye
        }
        for (i, (side, mirror, size)) in [(-1.0, 1.0, Params.Key.eyeScaleL), (1, -1, .eyeScaleR)].enumerated() {
            func center(_ p: Params) -> CGPoint { local(CGPoint(x: side * p[.eyeGap] + p[.gazeX], y: p[.eyeY] + p[.gazeY])) }
            places[.eye(i)] = Placement(position: center(p), scale: CGSize(width: 1, height: max(0.12, stickExtent(p) / stickExtent(b))))
            let pts = stick(b[.eyeLength] * b[size], b[.eyeAngle], b[.eyeBend], b[.eyeSharp]).map { q in
                let l = local(CGPoint(x: q.x * mirror, y: q.y)), o = local(.zero)
                return CGPoint(x: l.x - o.x, y: l.y - o.y)
            }
            pieces.append(Piece(id: "eye\(i)", chain: body + [.eye(i)], path: line(pts), strokes: [Stroke(paint: .ink, width: tier.eye)]))
        }
        if full > 0, b[.browShown] > 0.02 {
            places[.brow] = Placement(position: local(CGPoint(x: -b[.eyeGap] - 1 + p[.gazeX] * 0.6, y: p[.browY])), rotation: -(p[.browAngle] - b[.browAngle]) * .pi / 180,
                                      opacity: min(1, p[.browShown] * 2))
            let pts = stick(b[.browLength] * b[.browShown], 90 + b[.browAngle], (tier.rigid ? b : p)[.browBend] * b[.browShown], 0).map { q in
                let l = local(q), o = local(.zero)
                return CGPoint(x: l.x - o.x, y: l.y - o.y)
            }
            pieces.append(Piece(id: "brow", chain: body + [.brow], path: line(pts), strokes: [Stroke(paint: .ink, width: fine)]))
        }

        for piece in ringFront { pieces.append(with(piece, "c-", strokes: [casingOf(w)])) }
        for piece in ringFront { pieces.append(with(piece, "", strokes: [Stroke(paint: .ring, width: w)])) }

        // 小记号：声波（在听，从右边朝耳朵来）、欢呼线（做完）、z（休眠）；各自一组贴边加线
        // 小记号随框缩放（越荡越大），线宽除回去，粗细不跟着变
        let mark = { (width: Double, grown: Double) in [Stroke(paint: .paper, width: (width + 2 * casing) / grown), Stroke(paint: .ink, width: width / grown)] }
        if full > 0, b[.waves] > 0.02 {
            for i in 0..<full {
                func arc(_ p: Params) -> (Double, Double) {
                    let u = fract(p[.wavesPhase] + Double(i) / Double(full))
                    return (10 + 9 * (1 - u), min(1, sin(u * .pi) * 1.6) * p[.waves])
                }
                let (r, o) = arc(p), r0 = arc(b).0
                places[.wave(i)] = Placement(position: CGPoint(x: 80, y: 22), scale: CGSize(width: r / r0, height: r / r0), opacity: o)
                let pts = (0..<16).map { j -> CGPoint in
                    let t = -0.75 + 1.1 * Double(j) / 15
                    return CGPoint(x: cos(t) * r0, y: sin(t) * r0)
                }
                pieces.append(Piece(id: "wave\(i)", chain: [.wave(i)], path: line(pts), strokes: mark(fine, r / r0)))
            }
        }
        if full > 0, b[.burst] > 0.02 {
            let corner = local(CGPoint(x: -hw + 6, y: -cardH + 6)), back = -b[.rot] * .pi / 180
            for (i, deg) in (full > 1 ? [-100.0, -62, -24] : [-62]).enumerated() {
                let t = deg * .pi / 180
                let dir = CGPoint(x: sin(t) * cos(back) - -cos(t) * sin(back), y: sin(t) * sin(back) + -cos(t) * cos(back))
                func reach(_ p: Params) -> Double { 11 + 2 * (0.5 + 0.5 * sin(p[.burstPhase] * 5 + Double(i))) }
                let r0 = reach(p)
                places[.burst(i)] = Placement(position: CGPoint(x: corner.x + dir.x * r0, y: corner.y + dir.y * r0))
                let length = 6 * b[.burst]
                pieces.append(Piece(id: "burst\(i)", chain: body + [.burst(i)], path: line([.zero, CGPoint(x: dir.x * length, y: dir.y * length)]),
                                    strokes: mark(fine, 1)))
            }
        }
        if full > 0, b[.zees] > 0.02 {
            for i in 0..<(full < 2 ? 1 : 3) {
                func zee(_ p: Params) -> (u: Double, size: Double) {
                    let u = fract(p[.zeesPhase] / 4.8 + Double(i) / 3)
                    return (u, (5 + 5 * u) * p[.zees] * (full < 2 ? 1.4 : 1))
                }
                let now = zee(p), still = zee(b), grown = now.size / still.size
                places[.zee(i)] = Placement(position: CGPoint(x: 80 + 16 * now.u, y: 44 - 38 * now.u), scale: CGSize(width: grown, height: grown),
                                            opacity: min(1, sin(now.u * .pi) * 1.8) * p[.zees])
                let h = still.size / 2
                pieces.append(Piece(id: "zee\(i)", chain: [.zee(i)], path: line([CGPoint(x: -h, y: -h), CGPoint(x: h, y: -h), CGPoint(x: -h, y: h), CGPoint(x: h, y: h)]),
                                    strokes: mark(fine * (0.75 + 0.3 * now.u), grown)))
            }
        }
        return Drawing(pieces: pieces, places: places)
    }

    private static func with(_ piece: Piece, _ prefix: String, strokes: [Stroke]) -> Piece {
        Piece(id: prefix + piece.id, chain: piece.chain, path: piece.path, fill: piece.fill, strokes: strokes, ring: piece.ring, trim: piece.trim)
    }
}
