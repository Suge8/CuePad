import QuartzCore
import SwiftUI

extension CueLineRigView {
    /// 各笔的颜色（`Palette.cue`）按此刻的深浅解析好；环的颜色每拍一个，换拍时新旧两色都要
    struct Paints: Equatable {
        var ink, paper, flap, shine, echo, mark, markEdge: CGColor
        var ring: [CueBeat: CGColor]
        /// 环上是流动的一圈颜色的那几拍（`CueLine.ringLap`）：一圈 `stops` 个色（`cueFlow`），与静止那一刻的那组
        var flows: [CueBeat: Flow]

        struct Flow: Equatable {
            var around: [CGColor]
            var still: [CGColor]
        }

        static let stops = 24

        init(_ palette: Palette, in environment: EnvironmentValues) {
            func cg(_ color: Color) -> CGColor { color.resolve(in: environment).cgColor }
            (ink, paper, flap, echo) = (cg(palette.cueInk), cg(palette.cueCard), cg(palette.cueFlap), cg(palette.cue(.echo, .waiting)))
            shine = cg(palette.cue(.shine, .resting))
            (mark, markEdge) = (cg(palette.cue(.mark, .resting)), cg(palette.cue(.markEdge, .resting)))
            ring = Dictionary(uniqueKeysWithValues: CueBeat.allCases.map { ($0, cg(palette.cue(.ring, $0))) })
            flows = [:]
            let n = Self.stops
            for beat in CueBeat.allCases {
                guard let lap = CueLine.ringLap(beat) else { continue }
                let shift = CueLine.still(beat) / lap
                func color(_ i: Int, _ shift: Double) -> CGColor { cg(palette.cueFlow(beat, at: Double(i) / Double(n) + shift)) }
                flows[beat] = Flow(around: (0..<n).map { color($0, 0) }, still: (0...n).map { color($0, shift) })
            }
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

        /// 一笔上色：多半是描边本身；颜色流动的环是锥形渐变、笔画当遮罩（box 是渐变铺多大，center 是环心，都在这笔的坐标里）
        func paint(_ shape: CAShapeLayer, _ paint: CueLine.Paint, _ beat: CueBeat, ring box: CGRect, at center: CGPoint) -> CALayer {
            guard paint == .ring, let flow = flows[beat] else {
                shape.strokeColor = of(paint, beat)
                return shape
            }
            let gradient = CAGradientLayer()
            gradient.type = .conic
            gradient.bounds = box
            gradient.position = CGPoint(x: box.midX, y: box.midY)
            Self.center(gradient, at: center)
            let still = CueLine.still(of: beat)
            gradient.locations = Self.stops(rx: still[.ringRadiusX], ry: still[.ringRadiusY])
            gradient.colors = flow.still
            shape.strokeColor = ink
            shape.bounds = box
            shape.position = gradient.position
            gradient.mask = shape
            return gradient
        }

        @discardableResult static func center(_ gradient: CAGradientLayer, at center: CGPoint) -> (start: CGPoint, end: CGPoint) {
            let box = gradient.bounds
            let start = CGPoint(x: (center.x - box.minX) / box.width, y: (center.y - box.minY) / box.height)
            let end = CGPoint(x: start.x + 0.1, y: start.y)
            (gradient.startPoint, gradient.endPoint) = (start, end)
            return (start, end)
        }

        /// 颜色一格一格往前挪一个色标；从 since 那一刻、静止那一刻的相位起放（与各层同一个算法，开动时不跳色）
        func flow(_ gradient: CAGradientLayer, _ beat: CueBeat, since: Double) {
            guard let colors = flows[beat]?.around, let lap = CueLine.ringLap(beat) else { return }
            let n = Self.stops, step = lap < 0 ? n - 1 : 1
            let flow = CAKeyframeAnimation.steps("colors", (0..<n).map { k in (0...n).map { colors[($0 + k * step) % n] } }, over: abs(lap))
            flow.repeatCount = .infinity
            flow.isRemovedOnCompletion = false
            flow.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: LoopLayer.frameRate, preferred: LoopLayer.frameRate)
            flow.beginTime = since
            flow.timeOffset = CueLine.still(beat)
            gradient.add(flow, forKey: "flow")
        }

        /// 色标放在环上均匀的 N 个点（按环心的方位角：椭圆上均匀的参数在方位角上不均匀）
        private static func stops(rx: Double, ry: Double) -> [NSNumber] {
            (0...stops).map { i in
                guard i < stops else { return 1 }
                let t = Double(i) / Double(stops) * CueLine.tau
                let a = atan2(ry * sin(t), rx * cos(t))
                return NSNumber(value: (a < 0 ? a + CueLine.tau : a) / CueLine.tau)
            }
        }
    }
}
