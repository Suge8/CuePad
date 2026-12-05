import QuartzCore
import SwiftUI

extension CueLineRigView {
    /// 各笔的颜色（`Palette.cue`）按此刻的深浅解析好；环的颜色每拍一个，换拍时新旧两色都要
    struct Paints: Equatable {
        var ink, paper, flap, echo: CGColor
        var ring: [CueBeat: CGColor]
        /// 在想的光环：一圈 `stops` 个色（`cueThinking`），与静止那一刻的那组
        var thinking: [CGColor]
        var thinkingStill: [CGColor]

        static let stops = 24

        init(_ palette: Palette, in environment: EnvironmentValues) {
            func cg(_ color: Color) -> CGColor { color.resolve(in: environment).cgColor }
            (ink, paper, flap, echo) = (cg(palette.cueInk), cg(palette.cueCard), cg(palette.cueFlap), cg(palette.cue(.echo, .waiting)))
            ring = Dictionary(uniqueKeysWithValues: CueBeat.allCases.map { ($0, cg(palette.cue(.ring, $0))) })
            let shift = CueLine.still(.thinking) / CueLine.thinkingFlow
            thinking = (0..<Self.stops).map { cg(palette.cueThinking(at: Double($0) / Double(Self.stops))) }
            thinkingStill = (0...Self.stops).map { cg(palette.cueThinking(at: Double($0) / Double(Self.stops) + shift)) }
        }

        func of(_ paint: CueLine.Paint, _ beat: CueBeat) -> CGColor {
            switch paint {
            case .ink: ink
            case .paper: paper
            case .flap: flap
            case .ring: ring[beat]!
            case .echo: echo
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

        /// 一笔上色：多半是描边本身；在想的光环是锥形渐变、笔画当遮罩（box 是渐变铺多大，center 是环心，都在这笔的坐标里）
        func paint(_ shape: CAShapeLayer, _ paint: CueLine.Paint, _ beat: CueBeat, ring box: CGRect, at center: CGPoint) -> CALayer {
            guard paint == .ring, beat == .thinking else {
                shape.strokeColor = of(paint, beat)
                return shape
            }
            let gradient = CAGradientLayer()
            gradient.type = .conic
            gradient.bounds = box
            gradient.position = CGPoint(x: box.midX, y: box.midY)
            Self.center(gradient, at: center)
            let still = CueLine.still(of: .thinking)
            gradient.locations = Self.stops(rx: still[.rRx], ry: still[.rRy])
            gradient.colors = thinkingStill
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

        /// 颜色一格一格往前挪一个色标；按全局时钟对齐，同屏几只、常驻与换拍那组同相
        func flow(_ gradient: CAGradientLayer) {
            let n = Self.stops
            let flow = CAKeyframeAnimation(keyPath: "colors")
            flow.values = (0...n).map { k in (0...n).map { thinking[($0 + k) % n] } }
            flow.duration = CueLine.thinkingFlow
            flow.repeatCount = .infinity
            flow.isRemovedOnCompletion = false
            flow.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: LoopLayer.frameRate, preferred: LoopLayer.frameRate)
            let now = CACurrentMediaTime()
            flow.beginTime = gradient.convertTime(now, from: nil) - now.truncatingRemainder(dividingBy: CueLine.thinkingFlow)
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
