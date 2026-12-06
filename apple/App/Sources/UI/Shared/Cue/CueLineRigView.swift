import QuartzCore
import SwiftUI

/// 会动的那只头像 Cue，填满给它的方框。两组层叠在 stage 里（stage 把画布缩放到方框那么大）：
/// - steady：常驻的那组，每笔一层，挂这一拍烘好的一圈关键帧（`CueLineBake`），渲染服务循环放，App 进程不逐帧算；
/// - overlay：换拍、对事反应那几秒，按 60 帧/秒采样一路的样子放路径关键帧（`CueLineOverlay`），放着时 steady 藏起来，放完再露出来。
/// 不放（`idle` 为假，调用方按 `LoopsPlay` 给）时停在静止的那一刻，与 `CueLineFace` 画的一样，换拍直接换。
/// stir：Cue 本人那几件事各自最近一次的时刻（只给 48pt 以上的，调用方按 `Size.lively` 给），变了就反应一下。
struct CueLineRigView {
    let beat: CueBeat
    let idle: Bool
    var stir: CueMoments?

    final class Host: LoopHostBase {
        let stage = CALayer(), steady = CALayer(), overlay = CALayer()
        private var view: CueLineRigView?
        private var paints: Paints?
        private var built: (tier: CueLine.Tier, paints: Paints)?
        private var course: CueLineCourse?
        private var stirred: CueMoments?
        /// 每笔：挂变换与不透明度的那层（前后挨着、挂在同一串框上的几笔共用一层），各笔画的层（与 `CueLineBake.strokes` 同序）
        private var layers: [(holder: CALayer, strokes: [CAShapeLayer])] = []
        private var gradients: [CAGradientLayer] = []
        private var generation = 0

        #if os(iOS)
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            setUp(layer)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            update()
        }

        private var displayScale: CGFloat { traitCollection.displayScale }
        #else
        override init(frame: CGRect) {
            super.init(frame: frame)
            wantsLayer = true
            setUp(layer!)
        }

        override var isFlipped: Bool { true }

        override func layout() {
            super.layout()
            update()
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            update()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private var displayScale: CGFloat { window?.backingScaleFactor ?? 2 }
        #endif

        required init?(coder: NSCoder) { fatalError() }

        private func setUp(_ root: CALayer) {
            stage.anchorPoint = .zero
            stage.addSublayer(steady)
            stage.addSublayer(overlay)
            root.addSublayer(stage)
        }

        func show(_ view: CueLineRigView, paints: Paints) {
            (self.view, self.paints) = (view, paints)
            update()
        }

        private func update() {
            let side = min(bounds.width, bounds.height)
            guard side > 0, let view, let paints else { return }
            let tier = CueLine.Tier(side: side), scale = side / tier.view.width, now = CACurrentMediaTime()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            stage.bounds = tier.view
            stage.position = CGPoint(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2)
            stage.transform = CATransform3DMakeScale(scale, scale, 1)
            let contentsScale = displayScale * scale
            defer { for layer in [steady, overlay] { Self.rescale(layer, contentsScale) } }
            let stirred = stirred
            self.stirred = view.stir
            guard view.idle else {
                course = nil
                stop()
                if built?.tier != tier || built?.paints != paints || steadyBeat != view.beat { build(view.beat, tier, paints, since: nil) }
                return
            }
            guard var course, built?.tier == tier, built?.paints == paints else {
                stop()
                // 停着时摆的那一拍（开门落点藏着时是落地那张图的拍，`cueHeld`）与这次要放的不同：照常换拍过去，不直接跳
                let held = built?.tier == tier && built?.paints == paints ? steadyBeat : nil
                let changes = held.map { $0 != view.beat } ?? false
                var fresh = CueLineCourse(held ?? view.beat, since: now)
                if changes { fresh.change(to: view.beat, at: now) }
                self.course = fresh
                build(view.beat, tier, paints, since: now)
                if changes { CueLineOverlay.play(fresh, from: now, tier: tier, paints: paints, in: self) }
                return
            }
            var moved = false
            if let stir = view.stir, let stirred, stir != stirred {
                for event in CueLine.Stir.allCases {
                    guard let at = stir[event], at != stirred[event], Date.now.timeIntervalSince(at) < 1 else { continue }
                    moved = course.react(event, at: now - Date.now.timeIntervalSince(at)) || moved
                }
            }
            if view.beat != course.leg.beat {
                course.change(to: view.beat, at: now)
                build(view.beat, tier, paints, since: now)
                moved = true
            }
            self.course = course
            if moved { CueLineOverlay.play(course, from: now, tier: tier, paints: paints, in: self) }
        }

        private var steadyBeat: CueBeat?

        /// 换成这一拍的常驻那组：先摆静止的那一刻，烘好了再从 since 起放（since 为 nil 是不放）
        private func build(_ beat: CueBeat, _ tier: CueLine.Tier, _ paints: Paints, since: Double?) {
            generation += 1
            (built, steadyBeat) = ((tier, paints), beat)
            steady.sublayers?.forEach { $0.removeFromSuperlayer() }
            (layers, gradients) = ([], [])
            let drawing = CueLineBake.still(beat, tier: tier)
            var last: (chain: [CueLine.Frame], holder: CALayer)?
            for piece in drawing.pieces {
                let holder = last.flatMap { $0.chain == piece.chain ? $0.holder : nil } ?? {
                    let holder = CALayer()
                    holder.transform = CATransform3DMakeAffineTransform(drawing.transform(piece.chain))
                    holder.opacity = Float(drawing.opacity(piece.chain))
                    steady.addSublayer(holder)
                    return holder
                }()
                last = (piece.chain, holder)
                var strokes: [CAShapeLayer] = []
                for (s, stroke) in CueLineBake.strokes(piece).enumerated() {
                    let shape = Paints.shape(piece.path, fill: s == 0 ? piece.fill.map { paints.of($0, beat) } : nil, width: stroke?.width ?? 0)
                    (shape.strokeStart, shape.strokeEnd) = (piece.trim.lowerBound, piece.trim.upperBound)
                    if let stroke { holder.addSublayer(paints.paint(shape, stroke.paint, beat, ring: CueLineBake.box(piece), at: .zero)) } else { holder.addSublayer(shape) }
                    strokes.append(shape)
                }
                gradients += holder.sublayers?.compactMap { $0 as? CAGradientLayer } ?? []
                layers.append((holder, strokes))
            }
            guard let since else { return }
            for gradient in gradients { paints.flow(gradient, beat, since: since) }
            let token = generation
            Task { [weak self] in
                let bake = await CueLineBake.of(beat, tier: tier)
                guard let self, generation == token else { return }
                attach(bake, beat, tier, since: since)
            }
        }

        /// 小头像：形状一圈不变、只整组挪动缩放的那几层先叠成一张位图（shouldRasterize），每帧只按变换贴这张图，渲染服务不再逐帧重画各笔
        private func attach(_ bake: CueLineBake, _ beat: CueBeat, _ tier: CueLine.Tier, since: Double) {
            let begin = steady.convertTime(since, from: nil), rate = CueLine.frameRate(beat)
            func add(_ animation: CAAnimation, _ layer: CALayer, _ key: String) {
                let copy = animation.copy() as! CAAnimation
                copy.repeatCount = .infinity
                copy.isRemovedOnCompletion = false
                copy.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
                copy.beginTime = begin
                copy.timeOffset = CueLine.still(beat)
                layer.add(copy, forKey: key)
            }
            var placed = Set<ObjectIdentifier>(), reshaped = Set<ObjectIdentifier>()
            for ((holder, strokes), track) in zip(layers, bake.tracks) {
                if placed.insert(ObjectIdentifier(holder)).inserted {
                    for (n, animation) in track.holder.enumerated() { add(animation, holder, "h\(n)") }
                }
                for (shape, animations) in zip(strokes, track.strokes) {
                    for (n, animation) in animations.enumerated() { add(animation, shape, "s\(n)") }
                    if !animations.isEmpty { reshaped.insert(ObjectIdentifier(holder)) }
                }
            }
            guard tier.rigid else { return }
            for holder in steady.sublayers ?? [] where !reshaped.contains(ObjectIdentifier(holder)) && !(holder.sublayers ?? []).contains(where: { $0 is CAGradientLayer }) {
                holder.shouldRasterize = true
                holder.rasterizationScale = holder.sublayers?.first?.contentsScale ?? 2
            }
        }

        private func stop() {
            generation += 1
            for (holder, strokes) in layers { ([holder] + strokes).forEach { $0.removeAllAnimations() } }
            gradients.forEach { $0.removeAllAnimations() }
            [steady, overlay].forEach { $0.removeAllAnimations() }
            overlay.sublayers?.forEach { $0.removeFromSuperlayer() }
        }

        private static func rescale(_ layer: CALayer, _ scale: CGFloat) {
            for sub in (layer.sublayers ?? []) + [layer.mask].compactMap(\.self) {
                if sub.contentsScale != scale { sub.contentsScale = scale }
                if sub.shouldRasterize, sub.rasterizationScale != scale { sub.rasterizationScale = scale }
                rescale(sub, scale)
            }
        }
    }
}

#if os(iOS)
extension CueLineRigView: UIViewRepresentable {
    func makeUIView(context: Context) -> Host { Host(frame: .zero) }
    func updateUIView(_ host: Host, context: Context) { host.show(self, paints: Paints(context.environment.palette, in: context.environment)) }
}
#else
extension CueLineRigView: NSViewRepresentable {
    func makeNSView(context: Context) -> Host { Host(frame: .zero) }
    func updateNSView(_ host: Host, context: Context) { host.show(self, paints: Paints(context.environment.palette, in: context.environment)) }
}
#endif
