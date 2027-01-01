import QuartzCore
import SwiftUI

extension CueLineRigView {
    /// 各笔的颜色（`Palette.cue`）按此刻的深浅解析好；环的颜色每拍一个，换拍时新旧两色都要
    struct Paints: Equatable {
        var ink, paper, flap, shine, echo, mark, markEdge: CGColor
        var ring: [CueBeat: CGColor]
        /// 环上是流动的一圈颜色的那几拍（`CueLine.ringLap`）：一圈 `Ring.stops` 个色（`cueFlow`），末尾接回第一个
        var flows: [CueBeat: [CGColor]]

        init(_ palette: Palette, in environment: EnvironmentValues) {
            func cg(_ color: Color) -> CGColor { color.resolve(in: environment).cgColor }
            (ink, paper, flap, echo) = (cg(palette.cueInk), cg(palette.cueCard), cg(palette.cueFlap), cg(palette.cue(.echo, .waiting)))
            shine = cg(palette.cue(.shine, .resting))
            (mark, markEdge) = (cg(palette.cue(.mark, .resting)), cg(palette.cue(.markEdge, .resting)))
            ring = Dictionary(uniqueKeysWithValues: CueBeat.allCases.map { ($0, cg(palette.cue(.ring, $0))) })
            flows = Dictionary(uniqueKeysWithValues: CueBeat.allCases.filter { CueLine.ringLap($0) != nil }.map { beat in
                (beat, (0...Ring.stops).map { cg(palette.cueFlow(beat, at: Double($0) / Double(Ring.stops))) })
            })
        }

        func of(_ paint: CueLine.Paint, _ beat: CueBeat) -> CGColor {
            switch paint {
            case .ink: ink
            case .paper: paper
            case .flap: flap
            case .ring: ring[beat]!
            case .shine: shine
            case .echo: echo
            case .mark: mark
            case .markEdge: markEdge
            }
        }

        static func shape(_ path: CGPath, fill: CGColor?, width: Double) -> CAShapeLayer {
            let shape = CAShapeLayer()
            shape.path = path
            shape.fillColor = fill
            shape.lineWidth = width
            shape.lineCap = .round
            shape.lineJoin = .round
            return shape
        }

        /// 一笔上色：多半是描边本身；颜色流动的环是 `Ring`（box 是它铺多大，center 是环心，都在这笔的坐标里）
        func paint(_ shape: CAShapeLayer, _ paint: CueLine.Paint, _ beat: CueBeat, ring box: CGRect, at center: CGPoint) -> (layer: CALayer, ring: Ring?) {
            guard paint == .ring, let colors = flows[beat] else {
                shape.strokeColor = of(paint, beat)
                return (shape, nil)
            }
            shape.strokeColor = ink
            let ring = Ring(shape, colors, beat, box: box, at: center)
            return (ring.layer, ring)
        }
    }

    /// 颜色流动的环：笔画当遮罩，底下是一圈颜色的圆盘，压得和环一样扁；颜色流起来就是转这个盘。
    /// 不逐格换整组颜色（`colors` 的关键帧）：一次六百个颜色，交给系统时主线程逐个查色彩空间，换一拍要忙十毫秒。
    struct Ring {
        static let stops = 24

        let layer = CALayer()
        private let hub = CALayer(), wheel = CAGradientLayer()

        init(_ stroke: CAShapeLayer, _ colors: [CGColor], _ beat: CueBeat, box: CGRect, at center: CGPoint) {
            for layer in [layer, stroke] { (layer.bounds, layer.position) = (box, CGPoint(x: box.midX, y: box.midY)) }
            layer.mask = stroke
            let still = CueLine.still(of: beat), flat = still[.ringRadiusY] / still[.ringRadiusX]
            hub.position = center
            hub.transform = CATransform3DMakeScale(1, flat, 1)
            // 压扁了也盖得住整块
            let across = 2 * hypot(box.width, box.height / flat)
            wheel.type = .conic
            wheel.bounds = CGRect(x: 0, y: 0, width: across, height: across)
            (wheel.startPoint, wheel.endPoint) = (CGPoint(x: 0.5, y: 0.5), CGPoint(x: 1, y: 0.5))
            wheel.colors = colors
            wheel.transform = CATransform3DMakeRotation(CueLine.ringLap(beat).map { -CueLine.still(beat) / $0 * CueLine.tau } ?? 0, 0, 0, 1)
            hub.addSublayer(wheel)
            layer.addSublayer(hub)
        }

        /// 从 since 那一刻、静止那一刻的相位起放（与各层同一个算法，开动时不跳色），一格一格地转
        func flow(_ beat: CueBeat, since: Double) {
            guard let lap = CueLine.ringLap(beat) else { return }
            let step = (lap < 0 ? CueLine.tau : -CueLine.tau) / Double(Self.stops)
            let flow = CAKeyframeAnimation.steps("transform.rotation.z", (0..<Self.stops).map { Double($0) * step }, over: abs(lap))
            flow.repeatCount = .infinity
            flow.isRemovedOnCompletion = false
            flow.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: LoopLayer.frameRate, preferred: LoopLayer.frameRate)
            flow.beginTime = since
            flow.timeOffset = CueLine.still(beat)
            wheel.add(flow, forKey: "flow")
        }

        /// 圆盘跟着环心走
        func follow(_ centers: CAKeyframeAnimation) { hub.add(centers, forKey: "position") }

        func stop() { [hub, wheel].forEach { $0.removeAllAnimations() } }
    }
}
