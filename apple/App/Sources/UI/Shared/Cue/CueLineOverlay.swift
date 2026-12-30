import QuartzCore

/// 换拍、对事反应那几秒：从此刻起到动完（`CueLineCourse.end`），逐帧取样子（形状按那一刻的参数画），每笔一层放路径关键帧
/// （框的变换烘进路径里，线宽不跟着缩放），放着时常驻那组藏起来、放完再露出来。
/// 两拍之间笔画有出有没（眉、小记号、立着与折着的耳朵）：都排进一个顺序里，这一帧没有的那笔透明。
/// 环的新颜色从前中点往两边跑开：环每一段叠一层新色，露出的那截按 `CueLine.sweep` 逐帧算。
/// 一次一两百帧、每帧二十来笔，在后台取（`of`）；主线程只摆层（`play`）。
nonisolated struct CueLineOverlay: @unchecked Sendable {
    /// 一笔：`opacity` 是第一帧的不透明度，`fade` 是它逐帧的变化（一路不变的没有）
    private struct Row {
        let opacity: Double
        let fade: CAKeyframeAnimation?
        let shapes: [Shape]
    }

    /// 一笔里的一层：第一帧的样子，加逐帧的变化。`beat` 是照哪一拍上色（环换色时底下那层还是旧拍的）
    private struct Shape {
        let beat: CueBeat
        let path: CGPath
        let trim: ClosedRange<Double>
        let fill: CueLine.Paint?
        let stroke: CueLine.Stroke?
        let changes: [CAKeyframeAnimation]
    }

    /// 颜色流动的环在这组里的渐变铺满整张画布，渐变中心跟着环心走
    private static let canvas = CGRect(x: -20, y: -20, width: 140, height: 140)

    private let course: CueLineCourse
    private let start: Double
    private let rows: [Row]
    /// 环心每帧在哪
    private let centers: [CGPoint]

    var duration: Double { course.end - start }

    /// `rate`：每秒取几帧，两帧之间由渲染服务补。换拍时环的断口开合、笔画有出有没，逐帧跳的多，取满 60；自己演的一段笔画从头到尾是那几笔，30 就够
    @concurrent static func of(_ course: CueLineCourse, from start: Double, tier: CueLine.Tier, rate: Double = 60) async -> CueLineOverlay {
        CueLineOverlay(course, from: start, tier: tier, rate: rate)
    }

    private init(_ course: CueLineCourse, from start: Double, tier: CueLine.Tier, rate: Double) {
        let duration = course.end - start, count = max(2, Int((duration * rate).rounded(.up)))
        let times = (0...count).map { start + duration * Double($0) / Double(count) }
        let frames = times.map { t in
            let params = course.params(t, tier: tier)
            return CueLine.drawing(params, base: params, tier: tier)
        }
        let rings = times.map(course.leg.ring), beat = course.leg.beat, sweeping = rings.contains { $0.sweep != nil }
        /// 一路不变的不放
        func change(_ key: String, _ values: [Double], discrete: Bool = false) -> CAKeyframeAnimation? {
            values.contains { abs($0 - values[0]) > 1e-4 } ? Self.keyframes(key, values, over: duration, discrete: discrete) : nil
        }

        (self.course, self.start) = (course, start)
        centers = frames.map { $0.places[.ring]?.position ?? .zero }
        rows = Self.order(frames).map { id in
            let pieces = frames.map { frame in frame.pieces.first { $0.id == id } }
            let first = pieces.firstIndex { $0 != nil }!, template = pieces[first]!
            var last = Self.placed(template, in: frames[first])
            let paths = zip(pieces, frames).map { piece, frame in
                if let piece { last = Self.placed(piece, in: frame) }
                return last
            }
            // 两帧的路径点数不同（环在断口开合时一段的点数跟着变）渲染服务插不出中间那条，会画出一道穿过画面的线：这笔逐帧跳
            let shape = paths.allSatisfy { $0 == paths[0] } ? nil : Self.keyframes("path", paths, over: duration, discrete: Set(paths.map(Self.elements)).count > 1)
            let opacities = zip(pieces, frames).map { piece, frame in piece.map { frame.opacity($0.chain) } ?? 0 }
            let trims = pieces.map { $0?.trim ?? template.trim }
            let shapes = CueLineBake.strokes(template).enumerated().flatMap { s, stroke -> [Shape] in
                let widths = pieces.map { piece in piece.flatMap { s < $0.strokes.count ? $0.strokes[s].width : nil } ?? stroke?.width ?? 0 }
                /// 露出的那截逐帧跳（同 `CueLineBake.track`）
                func layer(_ beat: CueBeat, _ trims: [ClosedRange<Double>]) -> Shape {
                    let changes = [shape, change("lineWidth", widths), change("strokeStart", trims.map(\.lowerBound), discrete: true),
                                   change("strokeEnd", trims.map(\.upperBound), discrete: true)].compactMap(\.self)
                    return Shape(beat: beat, path: paths[0], trim: trims[0], fill: s == 0 ? template.fill : nil, stroke: stroke, changes: changes)
                }
                guard stroke?.paint == .ring, sweeping else { return [layer(beat, trims)] }
                let covered = zip(pieces, zip(trims, rings)).map { piece, pair in Self.cover(piece ?? template, pair.1.sweep).clamped(to: pair.0) }
                return [layer(rings[0].old, trims), layer(beat, covered)]
            }
            return Row(opacity: opacities[0], fade: change("opacity", opacities), shapes: shapes)
        }
    }

    /// 换掉上一段，从 `begin` 那一刻放起
    @MainActor func play(_ paints: CueLineRigView.Paints, in host: CueLineRigView.Host, from begin: Double) {
        let overlay = host.overlay
        func add(_ animation: CAKeyframeAnimation, _ key: String, to layer: CALayer) {
            animation.beginTime = begin
            layer.add(animation, forKey: key)
        }
        overlay.sublayers = nil
        for row in rows {
            let holder = CALayer()
            overlay.addSublayer(holder)
            holder.opacity = Float(row.opacity)
            if let fade = row.fade { add(fade, "opacity", to: holder) }
            for shape in row.shapes {
                let layer = CueLineRigView.Paints.shape(shape.path, fill: shape.fill.map { paints.of($0, shape.beat) }, width: shape.stroke?.width ?? 0)
                (layer.strokeStart, layer.strokeEnd) = (shape.trim.lowerBound, shape.trim.upperBound)
                for change in shape.changes { add(change, change.keyPath!, to: layer) }
                let painted = shape.stroke.map { paints.paint(layer, $0.paint, shape.beat, ring: Self.canvas, at: centers[0]) } ?? layer
                holder.addSublayer(painted)
                guard let gradient = painted as? CAGradientLayer else { continue }
                let ends = centers.map { CueLineRigView.Paints.center(gradient, at: $0) }
                add(Self.keyframes("startPoint", ends.map(\.start), over: duration), "start", to: gradient)
                add(Self.keyframes("endPoint", ends.map(\.end), over: duration), "end", to: gradient)
                paints.flow(gradient, shape.beat, since: (course.leg.since(of: shape.beat) ?? start) + begin - start)
            }
        }
        overlay.opacity = 0
        add(Self.keyframes("opacity", [1, 1], over: duration), "window", to: overlay)
        add(Self.keyframes("opacity", [0, 0], over: duration), "window", to: host.steady)
    }

    /// discrete：逐帧跳、不在两帧之间插
    private static func keyframes(_ key: String, _ values: [Any], over duration: Double, discrete: Bool = false) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: key)
        animation.values = values
        animation.duration = duration
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        if discrete {
            animation.calculationMode = .discrete
            animation.keyTimes = (0...values.count).map { NSNumber(value: Double($0) / Double(values.count)) }
        }
        return animation
    }

    private static func elements(_ path: CGPath) -> Int {
        var count = 0
        path.applyWithBlock { _ in count += 1 }
        return count
    }

    /// 各帧的笔画排成一个顺序：先见到的定下前后，后来才出现的插在它这一帧里前一笔的后面
    private static func order(_ frames: [CueLine.Drawing]) -> [String] {
        var order: [String] = []
        for frame in frames {
            var at = 0
            for piece in frame.pieces {
                if let i = order.firstIndex(of: piece.id) {
                    at = i + 1
                } else {
                    order.insert(piece.id, at: at)
                    at += 1
                }
            }
        }
        return order
    }

    private static func placed(_ piece: CueLine.Piece, in frame: CueLine.Drawing) -> CGPath {
        var transform = frame.transform(piece.chain)
        return piece.path.copy(using: &transform) ?? piece.path
    }

    /// 环这一段里已换成新色的那截（按长度的比例）：离前中点 sweep 以内的；nil 是整段
    private static func cover(_ piece: CueLine.Piece, _ sweep: Double?) -> ClosedRange<Double> {
        guard let sweep, let ts = piece.ring else { return 0...1 }
        let covered = ts.map { abs(remainder($0 - .pi / 2, CueLine.tau)) < sweep }
        guard let first = covered.firstIndex(of: true), let last = covered.lastIndex(of: true) else { return 0...0 }
        var points: [CGPoint] = []
        piece.path.applyWithBlock { element in
            if element.pointee.type == .moveToPoint || element.pointee.type == .addLineToPoint { points.append(element.pointee.points[0]) }
        }
        var lengths = [0.0]
        for (a, b) in zip(points, points.dropFirst()) { lengths.append(lengths.last! + hypot(b.x - a.x, b.y - a.y)) }
        let total = max(lengths.last!, 1e-9)
        return lengths[min(first, lengths.count - 1)] / total...lengths[min(last, lengths.count - 1)] / total
    }
}
