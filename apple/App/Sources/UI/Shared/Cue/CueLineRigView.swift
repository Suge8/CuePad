import QuartzCore
import SwiftUI

/// 会动的那只头像 Cue：每笔一层，挂上这一拍烘好的一圈关键帧（`CueLineBake`），交给渲染服务循环放，App 进程不逐帧算。
/// 不放（`idle` 为假，调用方按 `LoopsPlay` 给）时各层停在静止的那一刻，与 `CueLineFace` 画的一样。填满给它的方框。
struct CueLineRigView {
    let beat: CueBeat
    let idle: Bool

    struct Paints: Equatable {
        var ink, paper, flap, ring, echo: CGColor
        /// 在想的光环：一圈 `stops` 个色（`cueThinking`），与静止那一刻的那组
        var thinking: [CGColor]
        var thinkingStill: [CGColor]

        static let stops = 24

        init(_ palette: Palette, _ beat: CueBeat, in environment: EnvironmentValues) {
            func cg(_ color: Color) -> CGColor { color.resolve(in: environment).cgColor }
            (ink, paper, flap, ring, echo) = (cg(palette.cueInk), cg(palette.cueCard), cg(palette.cueFlap), cg(palette.cue(.ring, beat)), cg(palette.cue(.echo, beat)))
            let shift = CueLine.still(beat) / CueLine.thinkingFlow
            thinking = beat == .thinking ? (0..<Self.stops).map { cg(palette.cueThinking(at: Double($0) / Double(Self.stops))) } : []
            thinkingStill = beat == .thinking ? (0...Self.stops).map { cg(palette.cueThinking(at: Double($0) / Double(Self.stops) + shift)) } : []
        }

        func of(_ paint: CueLine.Paint) -> CGColor {
            switch paint {
            case .ink: ink
            case .paper: paper
            case .flap: flap
            case .ring: ring
            case .echo: echo
            }
        }
    }

    final class Host: LoopHostBase {
        private let canvas = CALayer()
        private var beat = CueBeat.resting
        private var paints: Paints?
        private var idle = false
        private var built: (beat: CueBeat, width: Double, paints: Paints, bake: CueLineBake)?
        /// 每笔：挂变换与不透明度的那层，各笔画的层（与 `Piece.strokes` 同序，只填色的一层）
        private var layers: [(holder: CALayer, strokes: [CAShapeLayer])] = []
        private var extra: [(CALayer, CAAnimation)] = []
        private var drawn: [CALayer] = []
        private var playing = false

        #if os(iOS)
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            layer.addSublayer(canvas)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            refresh()
        }

        private var displayScale: CGFloat { traitCollection.displayScale }
        #else
        override init(frame: CGRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer!.addSublayer(canvas)
        }

        override var isFlipped: Bool { true }

        override func layout() {
            super.layout()
            refresh()
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            refresh()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private var displayScale: CGFloat { window?.backingScaleFactor ?? 2 }
        #endif

        required init?(coder: NSCoder) { fatalError() }

        func show(_ view: CueLineRigView, paints: Paints) {
            (beat, idle, self.paints) = (view.beat, view.idle, paints)
            refresh()
        }

        private func refresh() {
            let side = min(bounds.width, bounds.height)
            guard side > 0, let paints else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let tier = CueLine.Tier(side: side), scale = side / tier.view.width
            canvas.anchorPoint = .zero
            canvas.bounds = tier.view
            canvas.position = CGPoint(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2)
            canvas.transform = CATransform3DMakeScale(scale, scale, 1)
            if built?.beat != beat || built?.width != tier.width || built?.paints != paints {
                let bake = CueLineBake.of(beat, tier: tier)
                build(bake, paints)
                built = (beat, tier.width, paints, bake)
            }
            let contentsScale = displayScale * scale
            for layer in drawn where layer.contentsScale != contentsScale { layer.contentsScale = contentsScale }
            play(idle)
            CATransaction.commit()
        }

        private func build(_ bake: CueLineBake, _ paints: Paints) {
            canvas.sublayers?.forEach { $0.removeFromSuperlayer() }
            (layers, extra, drawn, playing) = ([], [], [], false)
            let drawing = bake.still
            for piece in drawing.pieces {
                let holder = CALayer()
                holder.transform = CATransform3DMakeAffineTransform(drawing.transform(piece.chain))
                holder.opacity = Float(piece.chain.reduce(1.0) { $0 * (drawing.places[$1]?.opacity ?? 1) })
                var strokes: [CAShapeLayer] = []
                for (s, stroke) in CueLineBake.strokes(piece).enumerated() {
                    let shape = Self.shape(piece, fill: s == 0 ? piece.fill.map(paints.of) : nil)
                    shape.lineWidth = stroke?.width ?? 0
                    if stroke?.paint == .ring, !paints.thinking.isEmpty {
                        holder.addSublayer(thinkingRing(piece, mask: shape, paints))
                    } else {
                        shape.strokeColor = stroke.map { paints.of($0.paint) }
                        holder.addSublayer(shape)
                    }
                    strokes.append(shape)
                }
                canvas.addSublayer(holder)
                layers.append((holder, strokes))
                drawn += strokes + (holder.sublayers ?? [])
            }
        }

        private static func shape(_ piece: CueLine.Piece, fill: CGColor?) -> CAShapeLayer {
            let shape = CAShapeLayer()
            shape.path = piece.path
            shape.fillColor = fill
            shape.strokeStart = piece.trim.lowerBound
            shape.strokeEnd = piece.trim.upperBound
            shape.lineCap = .round
            shape.lineJoin = .round
            return shape
        }

        /// 锥形渐变以环心为中心，笔画当遮罩；颜色关键帧一格一格往前挪一个色标
        private func thinkingRing(_ piece: CueLine.Piece, mask: CAShapeLayer, _ paints: Paints) -> CALayer {
            let box = piece.path.boundingBoxOfPath, reach = max(abs(box.minX), abs(box.maxX), abs(box.minY), abs(box.maxY)) + mask.lineWidth
            let gradient = CAGradientLayer()
            gradient.type = .conic
            gradient.bounds = CGRect(x: -reach, y: -reach, width: 2 * reach, height: 2 * reach)
            gradient.position = .zero
            gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
            gradient.endPoint = CGPoint(x: 1, y: 0.5)
            let n = Paints.stops, ring = CueLine.still(of: .thinking)
            gradient.locations = CueLineBake.thinkingStops(rx: ring[.rRx], ry: ring[.rRy], count: n)
            gradient.colors = paints.thinkingStill
            mask.strokeColor = paints.ink
            mask.bounds = gradient.bounds
            mask.position = .zero
            gradient.mask = mask
            let flow = CAKeyframeAnimation(keyPath: "colors")
            flow.values = (0...n).map { k in (0...n).map { paints.thinking[($0 + k) % n] } }
            flow.duration = CueLine.thinkingFlow
            extra.append((gradient, flow))
            return gradient
        }

        private func play(_ on: Bool) {
            guard on != playing else { return }
            playing = on
            let bake = built?.bake
            let now = CACurrentMediaTime(), phase = CueLine.still(beat)
            func add(_ animation: CAAnimation, _ layer: CALayer, _ key: String) {
                let copy = animation.copy() as! CAAnimation
                copy.repeatCount = .infinity
                copy.isRemovedOnCompletion = false
                copy.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: LoopLayer.frameRate, preferred: LoopLayer.frameRate)
                copy.beginTime = layer.convertTime(now, from: nil)
                copy.timeOffset = phase
                layer.add(copy, forKey: key)
            }
            for (i, (holder, strokes)) in layers.enumerated() {
                guard on, let track = bake?.tracks[i] else {
                    ([holder] + strokes).forEach { $0.removeAllAnimations() }
                    continue
                }
                for (n, animation) in track.holder.enumerated() { add(animation, holder, "h\(n)") }
                for (shape, animations) in zip(strokes, track.strokes) {
                    for (n, animation) in animations.enumerated() { add(animation, shape, "s\(n)") }
                }
            }
            for (layer, animation) in extra {
                if on { add(animation, layer, "flow") } else { layer.removeAllAnimations() }
            }
        }
    }
}

#if os(iOS)
extension CueLineRigView: UIViewRepresentable {
    func makeUIView(context: Context) -> Host { Host(frame: .zero) }
    func updateUIView(_ host: Host, context: Context) { host.show(self, paints: Paints(context.environment.palette, beat, in: context.environment)) }
}
#else
extension CueLineRigView: NSViewRepresentable {
    func makeNSView(context: Context) -> Host { Host(frame: .zero) }
    func updateNSView(_ host: Host, context: Context) { host.show(self, paints: Paints(context.environment.palette, beat, in: context.environment)) }
}
#endif
