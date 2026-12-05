import CoreGraphics
import Foundation

/// 一次性的动作：进做完时落地跳两下（`entry`），对事的反应（`Stir`：发出一句那一扑、欸？、打字时凑过去看）。
/// 都是叠在此刻参数上的改动，s 是从开始起的秒数；会动的那只按时间采样（`CueLineCourse`）。
nonisolated extension CueLine {
    enum Stir: CaseIterable, Sendable {
        case said, needed, typed
    }

    /// 换到这一拍、连同进来时的动作，多久动完
    static func arrival(_ beat: CueBeat) -> Double { beat == .done ? 1.75 : transition }

    /// 进做完：过渡快弹完时起跳，落地压一下，再小跳一下，然后才是常驻的轻晃
    static func entry(_ beat: CueBeat, _ s: Double, _ p: inout Params) {
        guard beat == .done else { return }
        for (at, length, height) in [(0.55, 0.42, 9.0), (1.13, 0.34, 5.5)] {
            let hop = pulse(s, at, length), land = pulse(s, at + length, 0.16)
            p[.ty] -= height * hop
            p[.leg] *= 1 - 0.5 * hop
            p[.sy] *= 1 + 0.05 * hop - 0.1 * land
            p[.sx] *= 1 + 0.06 * land
            p[.rRx] += 3 * land
            p[.armLFore] += 14 * hop
            p[.armRFore] -= 14 * hop
        }
    }

    static func length(_ stir: Stir) -> Double {
        switch stir {
        case .said: 0.8
        case .needed: 1.9
        case .typed: Typing.ease + Typing.hold + Typing.release
        }
    }

    /// 从开始起这么久里不眨眼（整只在扑、在睁大眼睛时眨一下读成被吓到）
    static func hush(_ stir: Stir) -> Double {
        switch stir {
        case .said: 0.8
        case .needed: 0.65
        case .typed: 0
        }
    }

    /// level：打字时接着打，从上一次凑过去的程度接着凑（`typing` 在那一刻的值），不从头再凑一次
    static func stir(_ stir: Stir, _ s: Double, from level: Double = 0, _ p: inout Params) {
        switch stir {
        case .said:
            // 整只朝看的人凑近（变大一点、往下一沉）再弹回，环甩半拍，耳朵跟着抖
            let times = [0, 0.12, 0.3, 0.46, 0.62, 0.8]
            let grow = keys(s, times, [0, 0.1, -0.03, 0.012, 0, 0])
            p[.sx] *= 1 + grow
            p[.sy] *= 1 + grow
            p[.ty] += keys(s, times, [0, 2.5, -1, 0.3, 0, 0])
            p[.rot] += keys(s, times, [0, 4.5, -1.7, 0.6, 0, 0])
            p[.rCy] += keys(s - 0.06, times, [0, -0.6, 3, -1.8, 0.7, 0])
            p[.rRot] += keys(s - 0.06, times, [0, 0, 2.3, -1.7, 0.6, 0])
            p[.tw] += keys(s - 0.04, times, [0, -10, 12, -7, 3, 0])
        case .needed:
            // 欸？：往上一弹、眼睛睁大，再朝下看过去
            let times = [0, 0.12, 0.3, 0.5]
            p[.ty] += keys(s, times, [0, -4, 0.5, 0])
            p[.sy] *= 1 + keys(s, times, [0, 0.04, -0.015, 0])
            p[.eLen] *= 1 + keys(s, [0, 0.1, 0.45, 0.65], [0, 0.28, 0.28, 0])
            let look = keys(s, [0.45, 0.65, 1.65, 1.9], [0, 1, 1, 0])
            p[.gy] += 3.5 * look
            p[.gx] -= look
        case .typed:
            // 眼睛朝下面的输入框，上身也朝那边凑一点；停手一会再收回
            let lean = typing(s, from: level)
            p[.gy] += 3 * lean
            p[.gx] -= lean
            p[.ty] += 1.2 * lean
            p[.sy] *= 1 - 0.02 * lean
        }
    }

    enum Typing {
        static let ease = 0.25, hold = 1.6, release = 0.35
        /// 连着打时多久才重新数一次"停手一会"（每个字都重采一遍几秒的样子太费）
        static let refresh = 1.0
    }

    static func typing(_ s: Double, from level: Double) -> Double {
        keys(s, [0, Typing.ease, Typing.ease + Typing.hold, Typing.ease + Typing.hold + Typing.release], [level, 1, 1, 0])
    }

    /// 环在头像方框里的样子（pt，y 朝下，原点在方框左上）：接力的光落在它的前中点，到了让环亮一下
    struct RingSpot {
        let center: CGPoint
        let radii: CGSize
        let angle: Double
        let width: Double
        let front: CGPoint
    }

    static func ringSpot(_ beat: CueBeat, side: CGFloat) -> RingSpot {
        let tier = Tier(side: side), p = still(of: beat), k = side / tier.view.width
        let ring = drawing(p, base: p, tier: tier).places[.ring] ?? Placement()
        func view(_ q: CGPoint) -> CGPoint { CGPoint(x: (q.x - tier.view.minX) * k, y: (q.y - tier.view.minY) * k) }
        let front = CGPoint(x: 0, y: p[.rRy]).applying(ring.transform)
        return RingSpot(center: view(ring.position), radii: CGSize(width: p[.rRx] * k, height: p[.rRy] * k), angle: ring.rotation, width: tier.width * k,
                        front: view(front))
    }

    private static func pulse(_ s: Double, _ at: Double, _ length: Double) -> Double {
        let u = s - at
        return u >= 0 && u < length ? sin(u / length * .pi) : 0
    }

    /// 关键帧（各段两头缓动）在 s 处的值；times 之外取两头的值
    static func keys(_ s: Double, _ times: [Double], _ values: [Double]) -> Double {
        guard s > times[0] else { return values[0] }
        guard let i = times.firstIndex(where: { $0 >= s }) else { return values[values.count - 1] }
        let u = (s - times[i - 1]) / (times[i] - times[i - 1]), eased = u * u * (3 - 2 * u)
        return values[i - 1] + (values[i] - values[i - 1]) * eased
    }
}
