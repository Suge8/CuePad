import QuartzCore

/// 平时的动作第一档：常驻的待机循环（第二、三档在 `CueRig+Stir.swift`）。节奏写在这里（与 `LoopLayer` 的惯例一样，不进 `Motion`）。
/// 都挂在各容器的 `idle` 层与 `figure`、`upper` 上，不碰换拍的弹簧。
extension CueRig {
    /// 一条待机循环：signature 变了才换（换拍时没变的接着放，不从头来）。
    struct Loop {
        let name: String
        let layer: CALayer
        let keys: [String]
        let signature: String
        /// 按全局时钟对齐（同屏几只同相，`LoopLayer.Host.loop`）；false 的从此刻的 0 起（前倾这种一开就看得出起点的）
        var aligned = true
        let animation: () -> CAAnimation
    }

    /// 待机：呼吸、眨眼（含连眨）、黑环轻晃、手随呼吸轻摆，各拍共用这一份；在听多一个前倾摇摆；离开只慢慢深呼吸。nil 是停：
    /// 停掉的那几条从此刻的样子弹回原位，不跳。放不放由调用方按 `LoopsPlay` 定。
    func idle(_ beat: CueBeat?) {
        let now = root.convertTime(CACurrentMediaTime(), from: nil)
        var next: [String: Loop] = [:]
        if let beat { next = loops(beat) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (name, loop) in running where next[name]?.signature != loop.signature {
            Self.settle(loop.layer, keys: loop.keys, name: name, at: now)
        }
        for (name, loop) in next where running[name]?.signature != loop.signature {
            let animation = loop.animation()
            if loop.aligned {
                _ = LoopLayer.Host.loop(animation, on: loop.layer, key: name)
            } else {
                animation.repeatCount = .infinity
                animation.isRemovedOnCompletion = false
                animation.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: LoopLayer.frameRate, preferred: LoopLayer.frameRate)
                animation.beginTime = now
                loop.layer.add(animation, forKey: name)
            }
        }
        running = next
        CATransaction.commit()
    }

    private func loops(_ beat: CueBeat) -> [String: Loop] {
        let asleep = beat == .away
        let breath = asleep ? Breath.asleep : Breath.awake
        var loops: [Loop] = [Loop(name: "breath", layer: upper, keys: ["transform.scale.y", "transform.scale.x"], signature: "\(breath)") {
            Self.group([Self.keyframes("transform.scale.y", [0, breath.depth, 0], period: breath.period),
                        Self.keyframes("transform.scale.x", [0, -breath.depth * 0.45, 0], period: breath.period)], period: breath.period)
        }]
        if beat == .hearing {
            loops.append(Loop(name: "lean", layer: figure, keys: ["transform.rotation.z"], signature: "lean", aligned: false) {
                Self.keyframes("transform.rotation.z", [0, -Lean.angle, 0], period: Lean.period)
            })
        }
        let face = Self.faces[beat.still]!
        for container in containers {
            let name = "\(container.part).\(container.slot)"
            switch container.part {
            case .eyeL, .eyeR:
                guard !asleep, beat != .done else { continue }
                loops.append(Loop(name: name, layer: container.idle, keys: ["transform.scale.y"], signature: "blink") { Self.blinks() })
            case .ring:
                loops.append(Loop(name: name, layer: container.idle, keys: ["transform.rotation.z", "position.y"], signature: "ring") {
                    Self.group([Self.keyframes("transform.rotation.z", [0, Wobble.angle, 0, -Wobble.angle, 0], period: Wobble.period),
                                Self.keyframes("position.y", [0, Wobble.sink, 0, Wobble.sink, 0], period: Wobble.period)], period: Wobble.period)
                })
            case .armL, .armR:
                guard let arm = face.textures.first(where: { $0.part == container.part })?.arm else { continue }
                let shoulder = arm.shoulder.applying(face.poses[.body]!.matrix(anchor: Self.anchor(.body)).inverted())
                let side: CGFloat = container.part == .armL ? 1 : -1
                loops.append(Loop(name: name, layer: container.idle, keys: ["transform.rotation.z"], signature: "\(beat.still)\(breath)") { [idle = container.idle] in
                    Self.pin(idle, at: shoulder)
                    return Self.keyframes("transform.rotation.z", [0, Sway.angle * side, 0], period: breath.period)
                })
            case .body where container.slot == .sparkle && beat == .done:
                guard let spark = face.textures.first(where: { $0.slot == .sparkle }) else { continue }
                let center = CGPoint(x: spark.frame.midX, y: spark.frame.midY).applying(face.poses[.body]!.matrix(anchor: Self.anchor(.body)).inverted())
                loops.append(Loop(name: name, layer: container.idle, keys: ["transform.scale.x", "transform.scale.y", "transform.rotation.z"], signature: "spark") {
                    [idle = container.idle] in
                    Self.pin(idle, at: center)
                    return Self.group([Self.keyframes("transform.scale.x", [0, Twinkle.grow, 0], period: Twinkle.period),
                                       Self.keyframes("transform.scale.y", [0, Twinkle.grow, 0], period: Twinkle.period),
                                       Self.keyframes("transform.rotation.z", [0, Twinkle.turn, 0], period: Twinkle.period)], period: Twinkle.period)
                })
            default:
                break
            }
        }
        return Dictionary(uniqueKeysWithValues: loops.map { ($0.name, $0) })
    }

    // MARK: 节奏

    struct Breath: CustomStringConvertible {
        let period: Double
        let depth: Double
        static let awake = Breath(period: 3.4, depth: 0.016)
        static let asleep = Breath(period: 4.8, depth: 0.028)
        var description: String { "\(period)" }
    }

    /// 在听：整只前后倾（度、秒）
    enum Lean {
        static let angle = 2.5 * Double.pi / 180
        static let period = 3.4
    }

    /// 眨眼：11.6 秒一圈，2.4 秒眨一下，8.1 秒连眨两下
    enum Blinks {
        static let period = 11.6
        static let at = [2.4, 8.1, 8.42]
    }

    enum Wobble {
        static let period = 4.6
        static let angle = 0.022
        static let sink = 0.9
    }

    enum Sway {
        static let angle = 0.035
    }

    enum Twinkle {
        static let period = 2.3
        static let grow = 0.14
        static let turn = 0.2
    }

    // MARK: 动画

    static func keyframes(_ key: String, _ values: [Double], period: Double) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: key)
        animation.values = values
        animation.isAdditive = true
        animation.duration = period
        animation.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: values.count - 1)
        return animation
    }

    static func group(_ animations: [CAAnimation], period: Double) -> CAAnimationGroup {
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = period
        return group
    }

    /// 闭 60ms、合着 30ms、睁 90ms
    private static func blinks() -> CAKeyframeAnimation {
        var values: [Double] = [0], times: [Double] = [0]
        for at in Blinks.at {
            values += [0, -0.9, -0.9, 0]
            times += [at, at + 0.06, at + 0.09, at + 0.18]
        }
        values.append(0)
        times.append(Blinks.period)
        let blink = CAKeyframeAnimation(keyPath: "transform.scale.y")
        blink.values = values
        blink.keyTimes = times.map { NSNumber(value: $0 / Blinks.period) }
        blink.isAdditive = true
        blink.duration = Blinks.period
        return blink
    }

    /// 一次性的叠加关键帧：times 是秒（末一个就是时长）
    static func shot(_ layer: CALayer, _ key: String, _ values: [Double], times: [Double], at time: CFTimeInterval) {
        let animation = CAKeyframeAnimation(keyPath: key)
        animation.values = values
        animation.keyTimes = times.map { NSNumber(value: $0 / times.last!) }
        animation.isAdditive = true
        animation.duration = times.last!
        animation.beginTime = time
        animation.timingFunctions = Array(repeating: CAMediaTimingFunction(controlPoints: 0.33, 0, 0.3, 1), count: values.count - 1)
        layer.add(animation, forKey: nil)
    }

    /// 停掉一条循环：从此刻的样子弹回模型值（叠加式弹簧），不跳回原位。
    private static func settle(_ layer: CALayer, keys: [String], name: String, at now: CFTimeInterval) {
        let shown = layer.presentation()
        layer.removeAnimation(forKey: name)
        guard let shown else { return }
        for key in keys {
            guard let value = (shown.value(forKeyPath: key) as? NSNumber)?.doubleValue, let model = (layer.value(forKeyPath: key) as? NSNumber)?.doubleValue,
                  abs(value - model) > 1e-4 else { continue }
            layer.add(spring(key, from: value - model, Motion.Spring.nudge, at: now), forKey: nil)
        }
    }
}
