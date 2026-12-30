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
        // 歇着、等你、做完、出错会停上几小时：站着不动，隔一阵演一小段（`Stir` 里的那几种小动作，`CueLineRigView` 排），两段之间渲染服务没有活
        case .resting, .waiting, .done, .failed: []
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
