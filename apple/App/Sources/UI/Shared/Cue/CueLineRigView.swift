import QuartzCore
import SwiftUI

/// 会动的那只头像 Cue，填满给它的方框。两组层叠在 stage 里（stage 把画布缩放到方框那么大）：
/// - steady：常驻的那组，每笔一层，挂这一拍烘好的一圈关键帧（`CueLineBake`），渲染服务循环放，App 进程不逐帧算；
/// - overlay：换拍、对事反应、自己演一小段（`CueRhythm`）那几秒，在后台采样一路的样子放路径关键帧（`CueLineOverlay`），放着时 steady 藏起来，放完再露出来。
/// 停着（`LoopPlay.paused`）时停的是 stage 的钟，再放时从停下的那一刻接着走；静止的样子（`.still`）与 `CueLineFace` 画的一样，换拍直接换。
/// stir：Cue 本人那几件事各自最近一次的时刻（只给 48pt 以上的，调用方按 `Size.lively` 给），变了就反应一下。
struct CueLineRigView {
    let beat: CueBeat
    let play: LoopPlay
    var stir: CueMoments?

    final class Host: LoopHost {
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

        init() {
            super.init(in: nil)
            stage.anchorPoint = .zero
            stage.addSublayer(steady)
            stage.addSublayer(overlay)
            root.addSublayer(stage)
        }

        #if os(macOS)
        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            place()
        }
        #endif

        required init?(coder: NSCoder) { fatalError() }

        func show(_ view: CueLineRigView, paints: Paints) {
            (self.view, self.paints) = (view, paints)
            place()
        }

        override func place() {
            let side = min(bounds.width, bounds.height)
            guard side > 0, let view, let paints else { return }
            let tier = CueLine.Tier(side: side), scale = side / tier.view.width
            arrange {
                stage.bounds = tier.view
                stage.position = CGPoint(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2)
                stage.transform = CATransform3DMakeScale(scale, scale, 1)
                enact(view, tier, paints)
            }
        }

        /// 摆层、删层都不带隐式动画（删掉演完的那组会带出一段 0.25 秒的淡出，紧接着来的下一次换拍就整只从半透明淡进来），新摆的照此刻的缩放画清楚
        private func arrange(_ change: () -> Void) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            change()
            for layer in [steady, overlay] { Self.rescale(layer, displayScale * stage.transform.m11) }
            CATransaction.commit()
        }

        private func enact(_ view: CueLineRigView, _ tier: CueLine.Tier, _ paints: Paints) {
            let stirred = stirred, drawn = built?.tier == tier && built?.paints == paints
            self.stirred = view.stir
            // 藏着时换了拍、换了大小的接不上，往下走摆成静止的样子，露出来从那儿放起
            if view.play == .paused, drawn, course?.leg.beat == view.beat { return pause() }
            let resumed = resume(), now = now
            defer { fidget(tier, paints) }
            guard view.play == .going else {
                course = nil
                stop()
                build(view.beat, tier, paints, since: nil)
                return
            }
            guard var course, drawn else {
                stop()
                // 停着时摆的那一拍（开门落点藏着时是落地那张图的拍，`cueHeld`）与这次要放的不同：照常换拍过去，不直接跳
                if let steadyBeat, steadyBeat != view.beat, drawn {
                    var fresh = CueLineCourse(steadyBeat, since: now)
                    fresh.change(to: view.beat, at: now)
                    perform(fresh, from: now, tier, paints)
                } else {
                    self.course = CueLineCourse(view.beat, since: now)
                    build(view.beat, tier, paints, since: now)
                }
                return
            }
            var moved = resumed
            if let stir = view.stir, let stirred, stir != stirred {
                for (event, at) in stir.at {
                    guard at != stirred[event], Date.now.timeIntervalSince(at) < 1 else { continue }
                    moved = course.react(event, at: now - Date.now.timeIntervalSince(at)) || moved
                }
            }
            if view.beat != course.leg.beat {
                course.change(to: view.beat, at: now)
                moved = true
            }
            if moved, course.end > now { perform(course, from: now, tier, paints) }
        }

        /// stage 的钟：停着的那一段不算。`course` 与各层的动画都按它
        private var now: Double { stage.convertTime(CACurrentMediaTime(), from: nil) }

        /// 没人叫它时隔一阵自己演一小段（`CueRhythm`），两段之间一动不动。只有看得清、又会停很久的那几拍；一段一段接着排，换了拍从头数
        private func fidget(_ tier: CueLine.Tier, _ paints: Paints) {
            guard let view, view.play == .going, view.stir != nil, let rhythm = CueRhythm(view.beat) else {
                fidgeting?.task.cancel()
                fidgeting = nil
                return
            }
            guard fidgeting?.beat != view.beat else { return }
            fidgeting?.task.cancel()
            fidgeting = (view.beat, Task { [weak self] in
                var rhythm = rhythm
                while let (wait, act) = rhythm.next() {
                    guard (try? await Task.sleep(for: .seconds(wait), tolerance: .seconds(0.5))) != nil, let self else { return }
                    guard let course, course.end <= now, view.play == .going else { continue }
                    await play(act, tier, paints)
                }
            })
        }

        /// 这几拍站着不动，一个动作从头到尾长什么样只看是哪一拍、多大
        private func play(_ act: CueLine.Act, _ tier: CueLine.Tier, _ paints: Paints) async {
            guard let beat = view?.beat, let take = await take(act, beat, tier), !Task.isCancelled, let course, course.end <= now else { return }
            arrange { take.play(paints, in: self, from: now) }
            performing?.cancel()
            performing = Task {
                guard (try? await Task.sleep(for: .seconds(take.duration + 0.1))) != nil else { return }
                arrange { overlay.sublayers = nil }
            }
        }

        private func take(_ act: CueLine.Act, _ beat: CueBeat, _ tier: CueLine.Tier) async -> CueLineOverlay? {
            if act == .blink, let blink, blink.beat == beat, blink.tier == tier { return blink.take }
            var course = CueLineCourse(beat, since: 0)
            _ = course.react(.act(act), at: 0)
            let take = await CueLineOverlay.of(course, from: 0, tier: tier, rate: 30)
            guard view?.beat == beat else { return nil }
            if act == .blink { blink = (beat, tier, take) }
            return take
        }

        /// 眨眼隔几秒一次，算过就留着；别的一段两三秒、一份好几兆，演的时候现算
        private var blink: (beat: CueBeat, tier: CueLine.Tier, take: CueLineOverlay)?
        private var fidgeting: (beat: CueBeat, task: Task<Void, Never>)?

        /// 正演着的不再等它演完收掉，接着走时从停下的那一刻重取
        private func pause() {
            fidgeting?.task.cancel()
            fidgeting = nil
            guard stage.speed > 0 else { return }
            let now = now
            if let course, course.end > now { performing?.cancel() }
            (stage.timeOffset, stage.speed) = (now, 0)
        }

        private func resume() -> Bool {
            guard stage.speed == 0 else { return false }
            (stage.timeOffset, stage.speed) = (stage.timeOffset - root.convertTime(CACurrentMediaTime(), from: nil), 1)
            return true
        }

        /// 演 course 从 now 起的那几秒。样子在后台取，取好之前照旧放着原来的，取好了常驻那组与这一段一起换上；又来一件就从头取，换掉这次
        private func perform(_ course: CueLineCourse, from now: Double, _ tier: CueLine.Tier, _ paints: Paints) {
            self.course = course
            performing?.cancel()
            performing = Task.immediate {
                let performance = await CueLineOverlay.of(course, from: now, tier: tier)
                guard !Task.isCancelled else { return }
                arrange {
                    if steadySince != course.leg.since { build(course.leg.beat, tier, paints, since: course.leg.since) }
                    performance.play(paints, in: self, from: now)
                }
                guard (try? await Task.sleep(for: .seconds(performance.duration + 0.1))) != nil else { return }
                arrange { overlay.sublayers = nil }
            }
        }

        private var performing: Task<Void, Never>?
        private var steadyBeat: CueBeat?
        private var steadySince: Double?

        /// 换成这一拍的常驻那组：先摆静止的那一刻，烘好了再从 since 起放（since 为 nil 是不放）
        private func build(_ beat: CueBeat, _ tier: CueLine.Tier, _ paints: Paints, since: Double?) {
            generation += 1
            if built?.tier != tier || built?.paints != paints || steadyBeat != beat { draw(beat, tier, paints) }
            steadySince = since
            guard let since else { return }
            for gradient in gradients { paints.flow(gradient, beat, since: since) }
            let token = generation
            Task { [weak self] in
                let bake = await CueLineBake.of(beat, tier: tier)
                guard let self, generation == token else { return }
                attach(bake, beat, tier, since: since)
            }
        }

        private func draw(_ beat: CueBeat, _ tier: CueLine.Tier, _ paints: Paints) {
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
        }

        /// 小头像：形状一圈不变、只整组挪动缩放的那几层先叠成一张位图（shouldRasterize），每帧只按变换贴这张图，渲染服务不再逐帧重画各笔
        private func attach(_ bake: CueLineBake, _ beat: CueBeat, _ tier: CueLine.Tier, since: Double) {
            let rate = CueLine.frameRate(beat)
            func add(_ animation: CAAnimation, _ layer: CALayer, _ key: String) {
                let copy = animation.copy() as! CAAnimation
                copy.repeatCount = .infinity
                copy.isRemovedOnCompletion = false
                copy.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
                copy.beginTime = since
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
            performing?.cancel()
            for (holder, strokes) in layers { ([holder] + strokes).forEach { $0.removeAllAnimations() } }
            gradients.forEach { $0.removeAllAnimations() }
            [steady, overlay].forEach { $0.removeAllAnimations() }
            overlay.sublayers = nil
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
    func makeUIView(context: Context) -> Host { Host() }
    func updateUIView(_ host: Host, context: Context) { host.show(self, paints: Paints(context.environment.palette, in: context.environment)) }
}
#else
extension CueLineRigView: NSViewRepresentable {
    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ host: Host, context: Context) { host.show(self, paints: Paints(context.environment.palette, in: context.environment)) }
}
#endif
