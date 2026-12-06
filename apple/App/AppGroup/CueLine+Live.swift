import Foundation

/// 每拍的常驻动作，拆成各自一个周期的几件，每件在 0 时刻起算，`live` 依次叠上去：都是在这拍静止参数（`pose`）上加减、缩放，不写死数值，
/// 改静止的样子只改 `pose`。
/// 会动的那只把一拍烘成一圈关键帧，一圈长是几件周期的最小公倍数（`loop`）；所以各件的周期要取能凑到 10 秒内的数（3.6、4.5、6 凑起来是 18 秒）。
nonisolated extension CueLine {
    struct Motion: Sendable {
        let period: Double
        var blinks = false
        let apply: @Sendable (inout Params, Double) -> Void
    }

    static func motions(_ beat: CueBeat) -> [Motion] {
        switch beat {
        case .resting: [
            // 呼啦圈进动，身体反着晃，呼吸
            Motion(period: 4) { p, t in
                let a = t / 4 * tau
                p[.ringTilt] *= cos(a)
                p[.ringRadiusY] += 3.5 * sin(a)
                p[.ringY] += 1.5 * sin(a)
                p[.rot] += 3 * cos(a)
                p[.sy] *= 1 + 0.03 * sin(2 * a)
                p[.sx] *= 1 - 0.015 * sin(2 * a)
            },
            Motion(period: 4) { p, t in
                let f = flick(t, 4, 2.2, 0.4, 2)
                p[.earLift] += 0.9 * abs(f)
                p[.earTwist] += 20 * f
            },
            Motion(period: 8) { p, t in p[.gazeX] += 3.5 * (bump(t, 8, 0.8, 1.1) - bump(t, 8, 4.8, 1.1)) },
            blink(period: 4, at: 1.4),
        ]
        case .hearing: [
            Motion(period: 1.2) { p, t in
                let nod = bump(t, 1.2, 0, 0.5)
                p[.rot] += 3 * nod
                p[.gazeY] += 1.2 * nod
            },
            Motion(period: 1.2) { p, t in p[.earTwist] += 16 * flick(t, 1.2, 0.05, 0.3, 1.5) },
            Motion(period: 1.2) { p, t in p[.wavesPhase] += t / 1.2 },
            blink(period: 4.8, at: 2.6),
        ]
        case .thinking: [
            // 光环上的颜色流着走（`ringLap`），眉毛起伏，身体慢慢摇
            Motion(period: 2) { p, t in p[.ringY] += 1.5 * wave(t, 2) },
            Motion(period: 4) { p, t in p[.ringTilt] += 4 * wave(t, 4, 0.25) },
            Motion(period: 4.0 / 3) { p, t in
                p[.browBend] += 1.2 * wave(t, 4.0 / 3)
                p[.browY] -= 2.5 * wave(t, 4.0 / 3, 0.25)
                p[.browAngle] += 6 * wave(t, 4.0 / 3, 0.1)
            },
            Motion(period: 4) { p, t in
                p[.rot] += 8 * wave(t, 4)
                p[.gazeX] += 2.5 * wave(t, 4)
            },
            Motion(period: 4) { p, t in p[.earLift] += 0.5 * abs(flick(t, 4, 3.5, 0.4, 2)) },
        ]
        case .delegating: [
            // 缺口绕着转（环上的颜色跟着转，`ringLap`），腿原地踏步，一颠一颠、左右摇着走
            Motion(period: workingLap) { p, t in p[.ringStart] += t / workingLap * tau },
            Motion(period: 0.45) { p, t in
                let m = sin(t / 0.45 * tau)
                p[.legLiftL] += 3.5 * max(0, m)
                p[.legLiftR] += 3.5 * max(0, -m)
                p[.ty] -= 1.4 * abs(m)
                p[.rot] += 2.5 * m
            },
        ]
        case .waiting: [
            // 喂、喂：朝你踮两下脚（整只往前凑大一点、眼睛一亮、耳朵跟着扇），再歪着头左右晃着等；环往外一圈圈荡开
            Motion(period: 2.4) { p, t in
                let call = bump(t, 2.4, 0, 0.24) + bump(t, 2.4, 0.26, 0.24)
                p[.ty] -= 6 * call
                p[.legLength] += 5 * call
                p[.sy] *= 1 + 0.09 * call
                p[.sx] *= 1 + 0.04 * call
                p[.eyeLength] += 2.5 * call
                p[.rot] += 3 * call
                p[.earTwist] += 22 * flick(t, 2.4, 0, 0.5, 2)
            },
            Motion(period: 2.4) { p, t in
                let c = cycle(t, 2.4, 0.6), on = c < 1.5 ? sin(c / 1.5 * .pi) : 0
                p[.rot] += 6 * on * sin(c / 0.5 * tau)
            },
            Motion(period: 1.2) { p, t in p[.echoPhase] += t / 1.2 },
        ]
        case .done: [
            // 站在绿环上轻轻晃、眼睛笑着；隔一阵小跳一次（进入时跳两下在换拍里）；一直跳显傻
            Motion(period: 3.5) { p, t in
                p[.rot] += 2.5 * wave(t, 3.5)
            },
            Motion(period: 7) { p, t in
                let hop = bump(t, 7, 5.6, 0.38), land = bump(t, 7, 5.98, 0.16)
                p[.ty] -= 7 * hop
                p[.leg] *= 1 - 0.6 * hop
                p[.sy] *= 1 + 0.04 * hop - 0.08 * land
                p[.sx] *= 1 + 0.05 * land
                p[.ringRadiusX] += 2.5 * land
            },
            Motion(period: 7.0 / 6) { p, t in p[.burstPhase] += t / (7.0 / 6) * tau / 5 },
        ]
        case .failed: [
            // 红环断成两半，左半截吊着像钟摆一样摆；身体打个哆嗦，耳朵抽一下
            Motion(period: 1.5) { p, t in p[.ringHang] += 18 * wave(t, 1.5) },
            Motion(period: 3) { p, t in
                let shiver = flick(t, 3, 0.9, 0.4, 5)
                p[.tx] += 2.6 * shiver
                p[.rot] += 1.8 * shiver
            },
            Motion(period: 3) { p, t in p[.earTwist] += 14 * flick(t, 3, 2.1, 0.35, 1.5) },
        ]
        case .away: [
            // 很慢很深地呼吸，z 一个接一个从耳边冒出来，耳朵很久抽一下
            Motion(period: 4.8) { p, t in
                let b = wave(t, 4.8)
                p[.sy] *= 1 + 0.1 * b
                p[.sx] *= 1 - 0.04 * b
                p[.ringRadiusX] += b
            },
            Motion(period: 4.8) { p, t in p[.zeesPhase] += t },
            Motion(period: 9.6) { p, t in p[.earTwist] += 12 * flick(t, 9.6, 5.5, 0.35, 1.5) },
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
    static func loop(_ beat: CueBeat) -> Double {
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        let ticks = motions(beat).map { Int(($0.period * 60).rounded()) }.reduce(1) { $0 / gcd($0, $1) * $1 }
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
            p[.eyeLength] += (1.2 - p[.eyeLength]) * b
            p[.eyeAngle] += (90 - p[.eyeAngle]) * b
            p[.eyeBend] *= 1 - b
        }
    }
}
