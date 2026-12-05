import QuartzCore

/// 平时的动作第二、三档：偶发的小动作（`Fidget`，按 `CueFidgetClock` 的钟）与对事的反应（`Stir`、换到做完、出错时的 `react`）。
/// 只在 `stirring` 时做。都是一次性的叠加动画，挂在各容器的 `idle` 层与 `figure`、`upper` 上：随时被换拍打断，从此刻的样子接着走。
/// 借手（托腮、搭凉棚、挥手）用别的拍的那只手，换法与换拍同一套（`swapArm`：收到身后、新手伸出），到点醒一次换回来。
extension CueRig {
    enum Fidget: CaseIterable {
        case glance, tilt, hop, ringPop, legSwing, chin, shade, wave

        /// 钟的格长（秒）：每格中段随机一刻来一个，相邻两个隔 5.5–16.5 秒，平均 11 秒
        static let every = 11.0
        /// 换拍后至少这么久才来第一个
        static let settle = 4.0

        /// 哪一拍里能做什么：离开不动，在听只歪头，出错只张望、歪头（不跳不挥手）；借手的只在原来那只手空着的拍里
        static func allowed(in beat: CueBeat) -> [Fidget] {
            switch beat {
            case .resting: allCases
            case .hearing: [.tilt]
            case .thinking: [.glance, .tilt, .ringPop, .legSwing]
            case .delegating: [.glance, .tilt, .hop, .ringPop, .legSwing, .wave]
            case .waiting: [.glance, .tilt, .hop, .legSwing]
            case .done: [.tilt, .hop, .ringPop, .legSwing]
            case .failed: [.glance, .tilt]
            case .away: []
            }
        }

        /// 借谁的手、借多久（秒，从新手伸出起算）
        var borrow: (part: Part, face: String, hold: Double)? {
            switch self {
            case .chin: (.armL, CueBeat.thinking.still, 2.4)
            case .shade: (.armL, CueBeat.delegating.still, 2.2)
            case .wave: (.armR, CueBeat.done.still, 1.9)
            default: nil
            }
        }

        /// 第 slot 格做哪一个：不与上一格的重样
        static func pick(_ slot: Int, in beat: CueBeat) -> Fidget? {
            func raw(_ slot: Int, _ choices: [Fidget]) -> Fidget? {
                choices.isEmpty ? nil : choices[Int(roll(slot, 2) * Double(choices.count))]
            }
            let choices = allowed(in: beat)
            let last = raw(slot - 1, choices)
            return raw(slot, choices.count > 1 ? choices.filter { $0 != last } : choices)
        }

        /// 第 slot 格那一个在哪一刻（`CACurrentMediaTime`）
        static func moment(_ slot: Int) -> CFTimeInterval { (Double(slot) + 0.25 + 0.5 * roll(slot, 1)) * every }

        /// 同一格同一 salt 永远同一个数（0..<1）：同屏几只取到同一个动作
        static func roll(_ slot: Int, _ salt: UInt64) -> Double {
            var x = UInt64(bitPattern: Int64(slot)) &* 0x9E37_79B9_7F4A_7C15 &+ salt &* 0xD1B5_4A32_D192_ED03
            x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
            x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
            x ^= x >> 31
            return Double(x >> 11) / Double(UInt64(1) << 53)
        }
    }

    /// 对事的反应：用户发出一句（倾身点一下）、有会话转成等你（朝会话条那侧、往下看一眼）、在回复框打字（眼睛朝下面的输入框，停手一会再收回）
    enum Stir: CaseIterable {
        case said, needed, typed
    }

    func fidget(_ slot: Int, at time: CFTimeInterval) {
        guard stirring, time >= changed + Fidget.settle else { return }
        guard let pick = Fidget.pick(slot, in: beat) else { return }
        let side: Double = Fidget.roll(slot, 3) < 0.5 ? 1 : -1
        let at = root.convertTime(time, from: nil)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch pick {
        case .glance:
            look(beat == .thinking ? Look.up : Look.left, hold: 1.3, at: at)
        case .tilt:
            Self.shot(upper, "transform.rotation.z", [0, 0.075 * side, 0.075 * side, -0.01 * side, 0], times: [0, 0.38, 1.2, 1.55, 1.8], at: at)
        case .hop:
            hop(Hop.small, at: at)
        case .ringPop:
            for container in containers where container.part == .ring {
                let times = [0, 0.1, 0.28, 0.46, 0.62, 0.8]
                Self.shot(container.idle, "position.y", [0, 1.2, -6, 1.6, -0.6, 0], times: times, at: at)
                Self.shot(container.idle, "transform.rotation.z", [0, 0, 0.045 * side, -0.02 * side, 0.006 * side, 0], times: times, at: at)
            }
        case .legSwing:
            for container in containers where container.part == .legs {
                Self.pin(container.idle, at: Self.hips)
                let times = [0, 0.25, 0.55, 0.85, 1.15, 1.4]
                Self.shot(container.idle, "transform.rotation.z", [0, 0.06 * side, -0.05 * side, 0.04 * side, -0.02 * side, 0], times: times, at: at)
            }
        case .chin, .shade, .wave:
            borrow(pick, at: at)
        }
        CATransaction.commit()
    }

    /// 借一只别的拍的手：伸出来、做完再收回去换回这拍的手；中途换拍了（`generation` 变了）就不换回来，换拍自己会换手。
    private func borrow(_ fidget: Fidget, at time: CFTimeInterval) {
        guard let (part, donor, hold) = fidget.borrow, out[part] == face, arms[face]?[part] != nil else { return }
        build(donor)
        swapArm(part, to: donor, at: time)
        let shown = time + Swap.handover
        let back = shown + hold
        showSeal(face, from: time, until: back + Swap.handover + Swap.arrive)
        switch fidget {
        case .chin: look(Look.up, hold: hold - 0.5, at: shown + 0.15)
        case .shade: look(Look.left, hold: hold - 0.5, at: shown + 0.15)
        default:
            if let tuck = arms[donor]?[part]?.home.tuck {
                Self.shot(tuck, "transform.rotation.z", [0, -0.2, 0.12, -0.2, 0.12, 0], times: [0, 0.3, 0.6, 0.9, 1.2, 1.5], at: shown + Swap.arrive)
            }
        }
        let token = generation
        Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(back - CACurrentMediaTime()), tolerance: .milliseconds(30))) != nil,
                  let self, generation == token else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, generation == token else { return }
                prune()
            }
            swapArm(part, to: face, at: root.convertTime(back, from: nil))
            CATransaction.commit()
        }
    }

    /// 对一件事反应一下；time 是那件事发生的时刻（同屏几只同一刻起）
    func stir(_ event: Stir, at time: CFTimeInterval) {
        guard stirring, beat != .away else { return }
        let at = root.convertTime(time, from: nil)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch event {
        case .said:
            let times = [0, 0.16, 0.36, 0.62]
            Self.shot(upper, "transform.rotation.z", [0, 0.05, -0.008, 0], times: times, at: at)
            Self.shot(upper, "transform.scale.y", [0, -0.035, 0.01, 0], times: times, at: at)
            Self.shot(figure, "position.y", [0, 2, -0.5, 0], times: times, at: at)
        case .needed:
            look(Look.down, hold: 0.9, at: at + 0.3)
        case .typed:
            look(Look.down, hold: 1.6, at: at)
        }
        CATransaction.commit()
    }

    /// 换到做完：庆祝（原型 1.6 秒那段缩到头像的幅度）；换到出错：左右摇两下
    func react(to beat: CueBeat, at time: CFTimeInterval) {
        switch beat {
        case .done: celebrate(at: time)
        case .failed:
            Self.shot(figure, "transform.rotation.z", [0, -0.12, 0.1, -0.05, 0.025, 0], times: [0, 0.1, 0.22, 0.34, 0.46, 0.56], at: time)
        default: break
        }
    }

    /// 起跳拉长（手在这时举起、星光出来）→ 轻轻落地 → 高兴地左右晃两下，黑环落后半拍、手臂与折角跟着晃 → 停稳。
    /// 不做下蹲预备：换到做完那一下身体本来就矮下去一截（那一拍的人画得矮、换手时的挤压），再叠一个下蹲整只就扁了。
    private func celebrate(at time: CFTimeInterval) {
        hop(Hop.big, at: time)
        let times = Hop.big.times
        Self.shot(figure, "transform.rotation.z", [0, 0, 0, 0, 0, 0.05, -0.035, 0], times: times, at: time)
        for container in containers {
            switch container.part {
            case .ring:
                Self.shot(container.idle, "transform.rotation.z", [0, 0, -0.04, 0.015, 0.05, -0.025, 0.008, 0], times: times, at: time + 0.03)
            case .armL, .armR:
                let side: Double = container.part == .armL ? 1 : -1
                Self.shot(container.idle, "transform.rotation.z", [0, 0.2 * side, -0.16 * side, -0.08 * side, 0.18 * side, -0.08 * side, 0.02 * side, 0], times: times, at: time + 0.04)
            case .body where container.slot == .fold:
                Self.shot(container.idle, "transform.rotation.z", [0, -0.04, 0.1, 0.04, -0.1, 0.05, -0.015, 0], times: times, at: time + 0.05)
            default:
                break
            }
        }
    }

    /// 以脚底为锚的跳：身体压扁时变宽、拉长时变窄（体积大致守恒），黑环落后半拍
    private func hop(_ hop: Hop, at time: CFTimeInterval) {
        Self.shot(figure, "position.y", hop.rise, times: hop.times, at: time)
        Self.shot(figure, "transform.scale.y", hop.stretch, times: hop.times, at: time)
        Self.shot(figure, "transform.scale.x", hop.stretch.map { -$0 * 0.8 }, times: hop.times, at: time)
        for container in containers where container.part == .ring {
            Self.shot(container.idle, "position.y", hop.ring, times: hop.times, at: time + 0.03)
        }
    }

    /// 眼睛看一眼再收回：两只眼的位移（画布像素，左眼、右眼）。同一时刻只有一个看向（键 look），新的从此刻的眼位接着走
    private func look(_ offsets: (CGPoint, CGPoint), hold: Double, at time: CFTimeInterval) {
        for container in containers where container.slot == .eyes {
            let to = container.part == .eyeL ? offsets.0 : offsets.1
            let shown = container.idle.presentation()
            let group = CAAnimationGroup()
            group.animations = [("position.x", to.x, \CGPoint.x), ("position.y", to.y, \CGPoint.y)].map { key, value, axis in
                let from = shown.map { $0.position[keyPath: axis] - container.idle.position[keyPath: axis] } ?? 0
                let move = CAKeyframeAnimation(keyPath: key)
                move.values = [from, value, value, 0]
                move.keyTimes = [0, NSNumber(value: 0.2 / (hold + 0.45)), NSNumber(value: (0.2 + hold) / (hold + 0.45)), 1]
                move.isAdditive = true
                move.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 3)
                return move
            }
            group.duration = hold + 0.45
            group.beginTime = time
            group.fillMode = .backwards
            container.idle.add(group, forKey: "look")
        }
    }

    // MARK: 节奏

    /// 眼位取原来张望帧的六成：往左看时两眼也挨近（眼睛贴着脸面转过去），不是整对平移
    enum Look {
        static let left = (CGPoint(x: -9.5, y: -2.4), CGPoint(x: -20.6, y: 3))
        static let up = (CGPoint(x: 7, y: -2.4), CGPoint(x: 6, y: -3))
        static let down = (CGPoint(x: -2, y: 7.5), CGPoint(x: -3.5, y: 8))
    }

    struct Hop {
        let times: [Double]
        let rise: [Double]
        let stretch: [Double]
        let ring: [Double]

        /// 踮脚小跳
        static let small = Hop(times: [0, 0.1, 0.26, 0.4, 0.52, 0.7], rise: [0, 1.5, -6, 0, 0, 0], stretch: [0, -0.05, 0.04, -0.045, 0.012, 0],
                               ring: [0, -0.5, 3, -2, 0.5, 0])
        /// 庆祝：原型（200pt 舞台）的四成高
        static let big = Hop(times: [0, 0.14, 0.34, 0.5, 0.64, 0.8, 1.0, 1.6], rise: [0, 0, -22, -19, 0, 0, 0, 0],
                             stretch: [0, 0, 0.06, 0.015, -0.05, 0.02, -0.006, 0], ring: [0, 0, 6, 2, -4, 2, -0.6, 0])
    }

    /// 晃腿绕胯
    static let hips = CGPoint(x: 101.5, y: 163)
}

/// 偶发小动作的钟：全 App 一个，按 `CACurrentMediaTime` 分格（`Fidget.every`），每格一刻（`Fidget.moment`）把格号交给在听的每一只。
/// 同屏几只同一拍的头像在同一刻取到同一个动作；没有头像在听（都不在 `stirring`）时不计时，在听时一格醒一次。
final class CueFidgetClock {
    static let shared = CueFidgetClock()
    private let rigs = NSHashTable<CueRig>.weakObjects()
    private var ticking: Task<Void, Never>?

    func join(_ rig: CueRig) {
        rigs.add(rig)
        if ticking == nil { ticking = Task { [weak self] in await self?.tick() } }
    }

    func leave(_ rig: CueRig) {
        rigs.remove(rig)
        guard rigs.allObjects.isEmpty else { return }
        ticking?.cancel()
        ticking = nil
    }

    private func tick() async {
        while !rigs.allObjects.isEmpty {
            let now = CACurrentMediaTime()
            var slot = Int((now / CueRig.Fidget.every).rounded(.down))
            if CueRig.Fidget.moment(slot) <= now { slot += 1 }
            let at = CueRig.Fidget.moment(slot)
            guard (try? await Task.sleep(for: .seconds(at - now), tolerance: .milliseconds(50))) != nil else { return }
            for rig in rigs.allObjects { rig.fidget(slot, at: at) }
        }
        ticking = nil
    }
}
