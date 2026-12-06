import QuartzCore

/// 换拍、对事反应那几秒：从此刻起到动完（`CueLineCourse.end`），按 60 帧/秒逐帧取样子（形状按那一刻的参数画），每笔一层放路径关键帧
/// （框的变换烘进路径里，线宽不跟着缩放），放着时常驻那组藏起来、放完再露出来。新的事来了从此刻重采一遍，换掉旧的。
/// 两拍之间笔画有出有没（眉、小记号、立着与折着的耳朵）：都排进一个顺序里，这一帧没有的那笔透明。
/// 环的新颜色从前中点往两边跑开：环每一段叠一层新色，露出的那截按 `CueLine.sweep` 逐帧算。采一遍约 1～3 毫秒（一刻 0.02 毫秒）。
@MainActor enum CueLineOverlay {
    static let rate = 60.0
    /// 颜色流动的环在这组里的渐变铺满整张画布，渐变中心跟着环心走
    private static let canvas = CGRect(x: -20, y: -20, width: 140, height: 140)

    static func play(_ course: CueLineCourse, from t0: Double, tier: CueLine.Tier, paints: CueLineRigView.Paints, in host: CueLineRigView.Host) {
        let overlay = host.overlay
        overlay.sublayers?.forEach { $0.removeFromSuperlayer() }
        let end = course.end
        guard end > t0 else { return }
        let count = max(2, Int(((end - t0) * rate).rounded(.up)))
        let times = (0...count).map { t0 + (end - t0) * Double($0) / Double(count) }
        let params = times.map { course.params($0, tier: tier) }
        let frames = params.map { CueLine.drawing($0, base: $0, tier: tier) }
        let rings = times.map(course.leg.ring)
        let beat = course.leg.beat, old = rings[0].old, sweeping = rings.contains { $0.sweep != nil }
        let begin = overlay.convertTime(t0, from: nil), duration = end - t0
        /// discrete：逐帧跳、不在两帧之间插
        func keyframes(_ key: String, _ values: [Any], discrete: Bool = false) -> CAKeyframeAnimation {
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.values = values
            animation.beginTime = begin
            animation.duration = duration
            animation.preferredFrameRateRange = CAFrameRateRange(minimum: min(30, Float(rate)), maximum: Float(rate), preferred: Float(rate))
            if discrete {
                animation.calculationMode = .discrete
                animation.keyTimes = (0...values.count).map { NSNumber(value: Double($0) / Double(values.count)) }
            }
            return animation
        }
        /// 露出的那截逐帧跳（同 `CueLineBake.track`）
        func animate(_ layer: CALayer, _ key: String, _ values: [Double], discrete: Bool = false) {
            if values.contains(where: { abs($0 - values[0]) > 1e-4 }) { layer.add(keyframes(key, values, discrete: discrete), forKey: key) }
        }

        func paint(_ shape: CAShapeLayer, _ stroke: CueLine.Stroke, _ beat: CueBeat) -> CALayer {
            let layer = paints.paint(shape, stroke.paint, beat, ring: canvas, at: frames[0].places[.ring]?.position ?? .zero)
            guard let gradient = layer as? CAGradientLayer else { return layer }
            let centers = frames.map { CueLineRigView.Paints.center(gradient, at: $0.places[.ring]?.position ?? .zero) }
            gradient.add(keyframes("startPoint", centers.map(\.start)), forKey: "start")
            gradient.add(keyframes("endPoint", centers.map(\.end)), forKey: "end")
            paints.flow(gradient, beat, since: course.leg.since(of: beat) ?? t0)
            return layer
        }

        for id in order(frames) {
            let rows = frames.map { frame in frame.pieces.first { $0.id == id } }
            guard let template = rows.lazy.compactMap(\.self).first else { continue }
            var last = placed(template, in: frames[rows.firstIndex { $0 != nil }!])
            let paths = zip(rows, frames).map { row, frame in
                if let row { last = placed(row, in: frame) }
                return last
            }
            let holder = CALayer(), opacities = zip(rows, frames).map { row, frame in row.map { frame.opacity($0.chain) } ?? 0 }
            holder.opacity = Float(opacities[0])
            animate(holder, "opacity", opacities)
            for (s, stroke) in CueLineBake.strokes(template).enumerated() {
                let trims = rows.map { $0?.trim ?? template.trim }
                func shape(_ trims: [ClosedRange<Double>]) -> CAShapeLayer {
                    let shape = CueLineRigView.Paints.shape(paths[0], fill: s == 0 ? template.fill.map { paints.of($0, beat) } : nil, width: stroke?.width ?? 0)
                    // 两帧的路径点数不同（环在断口开合时一段的点数跟着变）渲染服务插不出中间那条，会画出一道穿过画面的线：这笔逐帧跳
                    shape.add(keyframes("path", paths, discrete: Set(paths.map(Self.elements)).count > 1), forKey: "path")
                    animate(shape, "lineWidth", rows.map { row in row.flatMap { s < $0.strokes.count ? $0.strokes[s].width : nil } ?? stroke?.width ?? 0 })
                    (shape.strokeStart, shape.strokeEnd) = (trims[0].lowerBound, trims[0].upperBound)
                    animate(shape, "strokeStart", trims.map(\.lowerBound), discrete: true)
                    animate(shape, "strokeEnd", trims.map(\.upperBound), discrete: true)
                    return shape
                }
                guard let stroke else {
                    holder.addSublayer(shape(trims))
                    continue
                }
                guard stroke.paint == .ring, sweeping else {
                    holder.addSublayer(paint(shape(trims), stroke, beat))
                    continue
                }
                holder.addSublayer(paint(shape(trims), stroke, old))
                let covered = zip(rows, zip(trims, rings)).map { row, pair in Self.cover(row ?? template, pair.1.sweep).clamped(to: pair.0) }
                holder.addSublayer(paint(shape(covered), stroke, beat))
            }
            overlay.addSublayer(holder)
        }

        overlay.opacity = 0
        let shown = keyframes("opacity", [1, 1]), hidden = keyframes("opacity", [0, 0])
        overlay.add(shown, forKey: "window")
        host.steady.add(hidden, forKey: "window")
        let token = UUID().uuidString
        overlay.name = token
        Task { @MainActor [weak overlay] in
            guard (try? await Task.sleep(for: .seconds(duration + 0.1))) != nil, let overlay, overlay.name == token else { return }
            // 关掉隐式动画：不然这次删层带出一段 0.25 秒的淡入淡出，紧接着来的下一次换拍整只从半透明淡进来
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            overlay.sublayers?.forEach { $0.removeFromSuperlayer() }
            CATransaction.commit()
        }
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
