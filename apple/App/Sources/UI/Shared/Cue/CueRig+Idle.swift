import QuartzCore

/// 平时的动作第一档：常驻的待机循环，每拍一套动法（`CueRig+Manner.swift`），遮住手和表情只看身体与黑环怎么动也分得出是哪一拍。
/// 第二、三档在 `CueRig+Stir.swift`。都挂在各容器的 `idle` 层与 `upper` 上，不碰换拍的弹簧。
/// 每层一条（一个组）：上身、两段黑环、两只眼、手、星光，层数与动画条数与拍无关，小头像也是这几条，只是参数不同。
extension CueRig {
    /// 一层上的一条循环：signature 变了才换（换拍时动法没变的接着放，不从头来）。
    struct Loop {
        let layer: CALayer
        let signature: String
        let tracks: [Track]
        var anchor: CGPoint?
        /// 眼睛那条里的眨眼：反应时单独从反应完了起重新数（`holdBlink`）
        var blink: Track?

        var animations: [CAAnimation] { (tracks + (blink.map { [$0] } ?? [])).map(\.animation) }
    }

    /// 换动法：旧的那条从此刻的样子弹回模型值（叠加式弹簧），新的从此刻起、从 0 起放（各轨在 0 时都是 0，含一开始慢慢挪到的偏移），
    /// 所以接上时不跳相位、不跳位置。同屏几只同一刻换拍，同一刻起，动作一致。nil 是停。放不放由调用方按 `LoopsPlay` 定。
    func idle(_ beat: CueBeat?) {
        let now = root.convertTime(CACurrentMediaTime(), from: nil)
        let next = beat.map(loops) ?? [:]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (name, loop) in running where next[name]?.signature != loop.signature {
            Self.settle(loop.layer, name: name, at: now)
        }
        for (name, loop) in next where running[name]?.signature != loop.signature {
            if let anchor = loop.anchor { Self.pin(loop.layer, at: anchor) }
            loop.layer.add(Self.group(loop.animations, from: now), forKey: name)
        }
        running = next
        CATransaction.commit()
    }

    /// 整只动的反应（扑一下、欸？）放着时不眨：常驻的眨眼从 end 起重新数。换的是同一组、同一起点，眼睛别的轨不跳相位
    func holdBlink(until end: CFTimeInterval) {
        for (name, loop) in running {
            // `animation(forKey:)` 给的那份不能改（改它是未定义行为，实测 Mac 上随后在别处崩掉），只读它的起点，另建一组
            guard let blink = loop.blink, let began = loop.layer.animation(forKey: name)?.beginTime else { continue }
            let restarted = blink.animation.copy() as! CAAnimation
            restarted.beginTime = end - began
            loop.layer.add(Self.group(loop.tracks.map(\.animation) + [restarted], from: began), forKey: name)
        }
    }

    private static func group(_ animations: [CAAnimation], from begin: CFTimeInterval) -> CAAnimationGroup {
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = forever
        group.isRemovedOnCompletion = false
        group.beginTime = begin
        group.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: LoopLayer.frameRate, preferred: LoopLayer.frameRate)
        return group
    }

    private func loops(_ beat: CueBeat) -> [String: Loop] {
        let manner = Manner.of(beat)
        let face = Self.faces[beat.still]!
        let toCanvas = face.poses[.body]!.matrix(anchor: Self.anchor(.body)).inverted()
        var loops: [String: Loop] = ["upper": Loop(layer: upper, signature: "\(beat)", tracks: manner.upper)]
        for container in containers {
            let name = "\(container.part).\(container.slot)"
            switch container.part {
            case .eyeL, .eyeR:
                let tracks = manner.eyes(container.part == .eyeL), blink = manner.blink?.track
                if !tracks.isEmpty || blink != nil { loops[name] = Loop(layer: container.idle, signature: "\(beat)", tracks: tracks, blink: blink) }
            case .ring:
                if !manner.ring.isEmpty { loops[name] = Loop(layer: container.idle, signature: "\(beat)", tracks: manner.ring) }
            case .armL, .armR:
                let tracks = manner.arm(container.part)
                guard !tracks.isEmpty, let arm = face.textures.first(where: { $0.part == container.part })?.arm else { continue }
                loops[name] = Loop(layer: container.idle, signature: "\(beat)", tracks: tracks, anchor: arm.shoulder.applying(toCanvas))
            case .body where container.slot == .sparkle:
                guard !manner.sparkle.isEmpty, let spark = face.textures.first(where: { $0.slot == .sparkle }) else { continue }
                let center = CGPoint(x: spark.frame.midX, y: spark.frame.midY).applying(toCanvas)
                loops[name] = Loop(layer: container.idle, signature: "\(beat)", tracks: manner.sparkle, anchor: center)
            default:
                break
            }
        }
        return loops
    }

    /// 循环组的时长：给 .infinity 时 Core Animation 一帧都不放，给一个够长的有限值（一年）
    static let forever: CFTimeInterval = 365 * 24 * 3600

    /// 一条轨：一个键上的叠加值，0 时刻都是 0。
    struct Track {
        let animation: CAAnimation

        /// 一段循环：values 在 times（秒，0 起、末一个就是周期）上，缓入缓出
        static func loop(_ key: String, _ values: [Double], _ times: [Double]) -> Track {
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.values = values
            animation.keyTimes = times.map { NSNumber(value: $0 / times.last!) }
            animation.isAdditive = true
            animation.duration = times.last!
            animation.repeatCount = .infinity
            animation.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: values.count - 1)
            return Track(animation: animation)
        }

        /// 正弦（phase 是起点的相位，0..<1，减掉起点的值使 0 时刻为 0）：平滑地一来一回、绕圈（两条差四分之一相位）
        static func wave(_ key: String, _ amplitude: Double, period: Double, phase: Double = 0) -> Track {
            let samples = 16
            let start = sin(2 * .pi * phase)
            let values = (0...samples).map { amplitude * (sin(2 * .pi * (phase + Double($0) / Double(samples))) - start) }
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.values = values
            animation.calculationMode = .cubic
            animation.isAdditive = true
            animation.duration = period
            animation.repeatCount = .infinity
            return Track(animation: animation)
        }

        /// 进这一拍后慢慢挪到一个偏移并一直留着（低头、前倾、黑环耷拉）
        static func ease(_ key: String, to value: Double, over duration: Double = 0.6) -> Track {
            let animation = CABasicAnimation(keyPath: key)
            animation.fromValue = 0
            animation.toValue = value
            animation.isAdditive = true
            animation.duration = duration
            animation.fillMode = .forwards
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            return Track(animation: animation)
        }
    }

    /// 眨眼：一圈 period 秒，在 at 那几秒各眨一下（闭 60ms、合着 30ms、睁 90ms）
    struct Blinking {
        let period: Double
        let at: [Double]
        var closed = 0.9

        var track: Track {
            var values: [Double] = [0], times: [Double] = [0]
            for at in at {
                values += [0, -closed, -closed, 0]
                times += [at, at + 0.06, at + 0.09, at + 0.18]
            }
            values.append(0)
            times.append(period)
            let blink = CAKeyframeAnimation(keyPath: "transform.scale.y")
            blink.values = values
            blink.keyTimes = times.map { NSNumber(value: $0 / period) }
            blink.isAdditive = true
            blink.duration = period
            blink.repeatCount = .infinity
            return Track(animation: blink)
        }
    }

    // MARK: 动画

    /// 一次性的叠加关键帧：times 是秒（末一个就是时长）
    static func shot(_ layer: CALayer, _ key: String, _ values: [Double], times: [Double], at time: CFTimeInterval) {
        let animation = CAKeyframeAnimation(keyPath: key)
        animation.values = values
        animation.keyTimes = times.map { NSNumber(value: $0 / times.last!) }
        animation.isAdditive = true
        animation.duration = times.last!
        animation.beginTime = time
        animation.timingFunctions = Array(repeating: CAMediaTimingFunction(controlPoints: 0.33, 0, 0.3, 1), count: values.count - 1)
        shots += 1
        layer.add(animation, forKey: "shot\(shots)")
    }

    /// 一次性关键帧各有各的键（小动作做到一半换拍时按键找出来收掉）
    private static var shots = 0

    /// 停掉一条循环：从此刻的样子弹回模型值（叠加式弹簧），不跳回原位。
    private static func settle(_ layer: CALayer, name: String, at now: CFTimeInterval) {
        let shown = layer.presentation()
        let keys = ((layer.animation(forKey: name) as? CAAnimationGroup)?.animations ?? []).compactMap { ($0 as? CAPropertyAnimation)?.keyPath }
        layer.removeAnimation(forKey: name)
        guard let shown else { return }
        for key in Set(keys) {
            guard let value = (shown.value(forKeyPath: key) as? NSNumber)?.doubleValue, let model = (layer.value(forKeyPath: key) as? NSNumber)?.doubleValue,
                  abs(value - model) > 1e-4 else { continue }
            layer.add(spring(key, from: value - model, Motion.Spring.nudge, at: now), forKey: nil)
        }
    }
}
