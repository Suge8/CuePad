import Foundation

/// 每拍的常驻动作（原型的 LIVE），拆成各自一个周期的几件，每件在 0 时刻起算，`live` 依次叠上去。
/// 会动的那只把一拍烘成一圈关键帧，一圈长是几件周期的最小公倍数（`loop`）；周期因此取整成能凑到 10 秒内的数（原型的 3.6、4.5、6 凑起来是 18 秒）。
nonisolated extension CueLine {
    struct Motion: Sendable {
        let period: Double
        var blinks = false
        /// 只给 40pt 以上的（`Tier.rigid` 为假）：小头像上动得太细、看不出
        var fine = false
        let apply: @Sendable (inout Params, Double) -> Void
    }

    static func motions(_ beat: CueBeat) -> [Motion] {
        switch beat {
        case .resting: [
            // 呼啦圈进动，身体反着晃，呼吸
            Motion(period: 4) { p, t in
                let a = t / 4 * tau
                p[.rRot] = -10 * cos(a)
                p[.rRy] = 10 + 3.5 * sin(a)
                p[.rCy] = 57 + 1.5 * sin(a)
                p[.rot] = 3 * cos(a)
                p[.sy] *= 1 + 0.03 * sin(2 * a)
                p[.sx] *= 1 - 0.015 * sin(2 * a)
            },
            Motion(period: 4) { p, t in
                let f = flick(t, 4, 2.2, 0.4, 2)
                p[.k] += 0.9 * abs(f)
                p[.tw] += 20 * f
            },
            Motion(period: 8) { p, t in p[.gx] += 3.5 * (bump(t, 8, 0.8, 1.1) - bump(t, 8, 4.8, 1.1)) },
            blink(period: 4, at: 1.4),
        ]
        case .hearing: [
            Motion(period: 1.2) { p, t in
                let nod = bump(t, 1.2, 0, 0.5)
                p[.rot] += 3 * nod
                p[.gy] += 1.2 * nod
            },
            Motion(period: 1.2) { p, t in p[.tw] += 16 * flick(t, 1.2, 0.05, 0.3, 1.5) },
            Motion(period: 1.2) { p, t in p[.wvPh] = t / 1.2 },
            blink(period: 4.8, at: 2.6),
        ]
        case .thinking: [
            // 光环上的颜色流着走（`ringLap`），眉毛起伏，身体慢慢摇
            Motion(period: 2) { p, t in p[.rCy] = 15 + 1.5 * wave(t, 2) },
            Motion(period: 4) { p, t in p[.rRot] = -6 + 4 * wave(t, 4, 0.25) },
            Motion(period: 4.0 / 3) { p, t in
                p[.bBend] = 1 + 1.2 * wave(t, 4.0 / 3)
                p[.bY] = -55 - 2.5 * wave(t, 4.0 / 3, 0.25)
                p[.bAng] = -6 + 6 * wave(t, 4.0 / 3, 0.1)
            },
            Motion(period: 4) { p, t in
                p[.rot] = 8 * wave(t, 4)
                p[.gx] = -2.5 + 2.5 * wave(t, 4)
            },
            Motion(period: 4) { p, t in p[.k] += 0.5 * abs(flick(t, 4, 3.5, 0.4, 2)) },
        ]
        case .delegating: [
            // 缺口绕着转（环上的颜色跟着转，`ringLap`），腿原地踏步，一颠一颠
            Motion(period: workingLap) { p, t in p[.rStart] = 0.3 + t / workingLap * tau },
            Motion(period: 0.45) { p, t in
                let m = sin(t / 0.45 * tau)
                p[.legL] = 3.5 * max(0, m)
                p[.legR] = 3.5 * max(0, -m)
                p[.ty] -= 1.4 * abs(m)
            },
        ]
        case .waiting: [
            // 朝你踮脚，大幅招手，环往外一圈圈荡开
            Motion(period: 1.8) { p, t in
                let tip = bump(t, 1.8, 0, 0.42)
                p[.ty] -= 5 * tip
                p[.legLen] += 4 * tip
                p[.rot] -= 3 * tip
            },
            Motion(period: 2.4) { p, t in
                let c = t.truncatingRemainder(dividingBy: 2.4), on = c < 1.5 ? sin(c / 1.5 * .pi) : 0
                p[.armLFore] = 100 - 35 * on * sin(c / 0.5 * tau)
                p[.armLAng] = 165 - 8 * on
            },
            Motion(period: 1.2) { p, t in p[.echoPh] = t / 1.2 },
            Motion(period: 2.4) { p, t in
                let f = flick(t, 2.4, 1.7, 0.4, 2)
                p[.k] += 0.8 * abs(f)
                p[.tw] += 18 * f
            },
        ]
        case .done: [
            // 站在绿环上轻轻晃、眼睛笑着、手举着跟着摆；隔一阵小跳一次（进入时跳两下在换拍里）。原型一直跳，显傻，改了
            Motion(period: 3.5) { p, t in
                let s = wave(t, 3.5)
                p[.rot] = 2.5 * s
                p[.armLFore] = 120 + 8 * s
                p[.armRFore] = 60 + 8 * s
            },
            Motion(period: 7) { p, t in
                let hop = bump(t, 7, 5.6, 0.38), land = bump(t, 7, 5.98, 0.16)
                p[.ty] = -3 - 7 * hop
                p[.leg] = 1 - 0.6 * hop
                p[.sy] *= 1 + 0.04 * hop - 0.08 * land
                p[.sx] *= 1 + 0.05 * land
                p[.rRx] = 38 + 2.5 * land
            },
            Motion(period: 7.0 / 6) { p, t in p[.burstPh] = t / (7.0 / 6) * tau / 5 },
        ]
        case .failed: [
            // 红环断成两半，左半截吊着像钟摆一样摆；身体打个哆嗦，耳朵抽一下
            Motion(period: 1.5) { p, t in p[.rHang] = 14 + 18 * wave(t, 1.5) },
            Motion(period: 3) { p, t in
                let shiver = flick(t, 3, 0.9, 0.4, 5)
                p[.tx] += 2.6 * shiver
                p[.rot] += 1.8 * shiver
            },
            Motion(period: 3) { p, t in p[.tw] += 14 * flick(t, 3, 2.1, 0.35, 1.5) },
        ]
        case .away: [
            // 很慢很深地呼吸，z 一个接一个从耳边冒出来，耳朵很久抽一下
            Motion(period: 4.8) { p, t in
                let b = wave(t, 4.8)
                p[.sy] *= 1 + 0.1 * b
                p[.sx] *= 1 - 0.04 * b
            },
            Motion(period: 4.8) { p, t in p[.zPh] = t },
            // 环跟着呼吸、耳朵抽一下：小头像上看不出，休眠是 Cue 待得最久的一拍，不放
            Motion(period: 4.8, fine: true) { p, t in p[.rRx] += wave(t, 4.8) },
            Motion(period: 9.6, fine: true) { p, t in p[.tw] += 12 * flick(t, 9.6, 5.5, 0.35, 1.5) },
        ]
        }
    }

    /// 常驻循环每秒几帧，按这拍动得多快给：休眠一口气 4.8 秒、32pt 上一帧走不到 0.2 像素，15 帧足够；没事 4 秒一圈，20 帧；
    /// 其余有快的（在听 1.2 秒一点头、工作中 0.45 秒一步、缺口转圈、出错打哆嗦、做完小跳、在想的眉毛与颜色流）要 30
    static func frameRate(_ beat: CueBeat) -> Float {
        switch beat {
        case .away: 15
        case .resting: 20
        case .hearing, .thinking, .delegating, .waiting, .done, .failed: 30
        }
    }

    /// 工作中的环转一圈的时长
    private static let workingLap = 0.9

    /// 环上是一圈流动的颜色的那几拍（色在 `Palette.cueFlow`）：流一圈几秒，nil 是一个颜色。
    /// 在想的慢慢流；工作中的朝缺口转的方向、同一个速度流（负的），看起来是整个环在转
    static func ringLap(_ beat: CueBeat) -> Double? {
        switch beat {
        case .thinking: 2
        case .delegating: -workingLap
        case .resting, .hearing, .waiting, .done, .failed, .away: nil
        }
    }

    /// 一拍的常驻动作多久完整重复一次（各件周期按 1/60 秒取整后的最小公倍数）
    static func loop(_ beat: CueBeat, small: Bool = false) -> Double {
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        let ticks = motions(beat).filter { !(small && $0.fine) }.map { Int(($0.period * 60).rounded()) }.reduce(1) { $0 / gcd($0, $1) * $1 }
        return Double(ticks) / 60
    }

    private static func wave(_ t: Double, _ period: Double, _ phase: Double = 0) -> Double { sin((t / period + phase) * tau) }

    private static func cycle(_ t: Double, _ period: Double, _ at: Double) -> Double {
        ((t - at).truncatingRemainder(dividingBy: period) + period).truncatingRemainder(dividingBy: period)
    }

    private static func bump(_ t: Double, _ period: Double, _ at: Double, _ length: Double) -> Double {
        let u = cycle(t, period, at)
        return u < length ? sin(u / length * .pi) : 0
    }

    private static func flick(_ t: Double, _ period: Double, _ at: Double, _ length: Double, _ count: Double) -> Double {
        let u = cycle(t, period, at)
        return u < length ? sin(u / length * .pi * 2 * count) * (1 - u / length) : 0
    }

    private static func blink(period: Double, at: Double) -> Motion {
        Motion(period: period, blinks: true) { p, t in
            let b = bump(t, period, at, 0.18)
            p[.eLen] += (1.2 - p[.eLen]) * b
            p[.eAng] += (90 - p[.eAng]) * b
            p[.eBend] *= 1 - b
        }
    }
}
