import CoreGraphics
import Foundation

/// 一次性的动作：换到一拍时的那段表演（`Move`），对事的反应（`Stir`：发出一句那一扑、欸？、打字时凑过去看）。
/// 都是叠在此刻参数上的改动，s 是从开始起的秒数；会动的那只按时间采样（`CueLineCourse`）。
nonisolated extension CueLine {
    enum Stir: CaseIterable, Sendable {
        case said, needed, typed
    }

    static func length(_ stir: Stir) -> Double {
        switch stir {
        case .said: 0.9
        case .needed: 1.9
        case .typed: Typing.ease + Typing.hold + Typing.release
        }
    }

    /// 从开始起这么久里不眨眼（整只在扑、在睁大眼睛时眨一下读成被吓到）
    static func hush(_ stir: Stir) -> Double {
        switch stir {
        case .said: 0.9
        case .needed: 0.7
        case .typed: 0
        }
    }

    /// level：打字时接着打，从上一次凑过去的程度接着凑（`typing` 在那一刻的值），不从头再凑一次
    static func stir(_ stir: Stir, _ s: Double, from level: Double = 0, _ p: inout Params) {
        switch stir {
        case .said:
            // 先往下收一下，再整只往上朝看的人扑出去（变大一点、前倾），回弹过头一点再落定；环慢半拍跟上，耳朵跟着甩
            let times = [0, 0.12, 0.3, 0.48, 0.66, 0.9]
            let grow = keys(s, times, [0, -0.06, 0.12, -0.035, 0.01, 0])
            p[.sx] *= 1 + grow
            p[.sy] *= 1 + grow
            p[.ty] += keys(s, times, [0, 2, -7, 2.5, -0.6, 0])
            p[.rot] += keys(s, times, [0, -3, 7, -2.5, 0.8, 0])
            p[.ringY] += keys(s - 0.06, times, [0, 1.5, -5, 3, -1, 0])
            p[.ringTilt] += keys(s - 0.06, times, [0, -1, 3, -2, 0.6, 0])
            p[.earTwist] += keys(s - 0.04, times, [0, 10, -24, 14, -5, 0])
        case .needed:
            // 欸？：先一缩，往上一弹、眼睛睁大，落下时压一下，再朝下看过去；耳朵跟着甩
            let times = [0, 0.1, 0.26, 0.44, 0.6]
            let stretch = keys(s, times, [0, -0.07, 0.08, -0.03, 0])
            p[.ty] += keys(s, times, [0, 2, -9, 1.5, 0])
            p[.sy] *= 1 + stretch
            p[.sx] *= 1 - 0.6 * stretch
            p[.earTwist] += keys(s - 0.03, times + [0.75], [0, 8, -20, 10, -3, 0])
            p[.eyeLength] *= 1 + keys(s, [0, 0.1, 0.5, 0.7], [0, 0.35, 0.35, 0])
            let look = keys(s, [0.5, 0.7, 1.65, 1.9], [0, 1, 1, 0])
            p[.gazeY] += 3.5 * look
            p[.gazeX] -= look
        case .typed:
            // 朝下面的输入框凑过去看：整只往下压一点、往那边歪，眼睛睁大朝下，耳朵竖起来听；停手一会再收回
            let lean = typing(s, from: level)
            p[.gazeY] += 4.5 * lean
            p[.gazeX] -= 1.5 * lean
            p[.eyeLength] *= 1 + 0.2 * lean
            p[.ty] += 3 * lean
            p[.sy] *= 1 - 0.06 * lean
            p[.sx] *= 1 + 0.03 * lean
            p[.rot] -= 4 * lean
            p[.earLift] += 0.5 * lean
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
        let front = CGPoint(x: 0, y: p[.ringRadiusY]).applying(ring.transform)
        return RingSpot(center: view(ring.position), radii: CGSize(width: p[.ringRadiusX] * k, height: p[.ringRadiusY] * k), angle: ring.rotation, width: tier.width * k,
                        front: view(front))
    }

    /// 关键帧（各段两头缓动）在 s 处的值；times 之外取两头的值
    static func keys(_ s: Double, _ times: [Double], _ values: [Double]) -> Double {
        guard s > times[0] else { return values[0] }
        guard let i = times.firstIndex(where: { $0 >= s }) else { return values[values.count - 1] }
        let u = (s - times[i - 1]) / (times[i] - times[i - 1]), eased = u * u * (3 - 2 * u)
        return values[i - 1] + (values[i] - values[i - 1]) * eased
    }
}

// MARK: 换拍：每个去向一段表演（预备、主动作、过头回弹、落定），关键姿势是排出来的，不是两头的中间值

nonisolated extension CueLine {
    /// 一段表演：几张关键姿势（`Pose`），两头是来处此刻的样子与去向常驻那段此刻的样子；没排的键照这张的总进度 k 在两头之间取
    struct Move {
        let length: Double
        let poses: [Pose]
    }

    struct Pose {
        let at: Double
        let k: Double
        let set: [Params.Key: Target]

        init(_ at: Double, k: Double, _ set: [Params.Key: Target] = [:]) { (self.at, self.k, self.set) = (at, k, set) }
    }

    enum Target {
        /// 照这张的总进度取，再加多少
        case add(Double)
        /// 就是这个值
        case at(Double)
        /// 去向那拍此刻的样子再加多少：跟着静止参数走，改了 `pose` 不用回来改表演
        case to(Double)
    }

    /// 换拍时环上新颜色占到哪（s 是换拍起的秒数）：离前中点（环上参数 π/2）这么远（弧度）以内是新颜色；nil 是整圈都新了。
    /// 0.2 秒内跑满：一眼就知道换了状态，不等表演
    static func sweep(_ s: Double) -> Double? {
        s >= 0.2 ? nil : max(0, (s - 0.02) / 0.16) * .pi * 1.05
    }

    /// s 秒时的样子：a 是来处此刻的样子，b 是去向常驻那段此刻的样子；各键穿过各张关键姿势，在极值处停稳、经过处不停。
    /// reach：排出来的姿势离两头之间的那条直路走多远（小头像演得小一点，`reach(_:)`）
    static func perform(_ move: Move, _ s: Double, from a: Params, to b: Params, reach: Double = 1) -> Params {
        let times = [0] + move.poses.map(\.at) + [move.length]
        var q = b
        for key in Params.Key.allCases {
            // 缺口从哪起是个角度：两头各取离对方最近的那一圈，离开工作中时缺口不倒着转好几圈回去
            let y = b[key], x = key == .ringStart ? y + remainder(a[key] - y, tau) : a[key]
            var values = [x] + move.poses.map { pose in
                // 眉与小记号没排的话，要走的在预备那一下就收掉，要来的在主动作那一下才出来：跟着总进度慢慢变，一路是一个淡淡的点
                let plain = shown.contains(key) ? (y < x || pose.k >= 0.5 ? y : x) : x + (y - x) * pose.k
                let posed = switch pose.set[key] {
                case nil: plain
                case .add(let d): plain + d
                case .at(let v): v
                case .to(let d): y + d
                }
                return plain + (posed - plain) * reach
            } + [y]
            if key == .ringStart { values[values.count - 1] = y + tau * ((values[values.count - 2] - y) / tau).rounded() }
            q[key] = curve(s, times, values)
        }
        // 眼睛换朝向（竖条 ↔ 笑眼、睡眼）时挤成一点再张开：一笔斜着转过去像皱眉
        let turn = b[.eyeAngle] - a[.eyeAngle]
        if abs(turn) > 1 { q[.eyeLength] *= 1 - 0.85 * sin(min(1, max(0, (q[.eyeAngle] - a[.eyeAngle]) / turn)) * .pi) }
        return q
    }

    private static let shown: Set<Params.Key> = [.browShown, .zees, .burst, .waves, .echo]

    /// 演多大：32pt 起的小头像在行里、底栏，蹦得太高会压到邻行
    static func reach(_ tier: Tier) -> Double {
        switch tier {
        case .large, .medium: 1
        case .small: 0.6
        case .tiny: 0.4
        }
    }

    /// 过各点的三次曲线：极值点（两边都比它高或都比它低）与两头斜率为零、在那停稳；经过的点取两边斜率的调和平均，不冲过头
    private static func curve(_ s: Double, _ times: [Double], _ values: [Double]) -> Double {
        guard s > times[0] else { return values[0] }
        guard let i = times.firstIndex(where: { $0 >= s }) else { return values[values.count - 1] }
        func slope(_ j: Int) -> Double {
            guard j > 0, j < times.count - 1 else { return 0 }
            let l = (values[j] - values[j - 1]) / (times[j] - times[j - 1]), r = (values[j + 1] - values[j]) / (times[j + 1] - times[j])
            return l * r > 0 ? 2 * l * r / (l + r) : 0
        }
        let h = times[i] - times[i - 1], u = (s - times[i - 1]) / h, u2 = u * u, u3 = u2 * u
        return (2 * u3 - 3 * u2 + 1) * values[i - 1] + (u3 - 2 * u2 + u) * h * slope(i - 1) + (-2 * u3 + 3 * u2) * values[i] + (u3 - u2) * h * slope(i)
    }

    /// 从 from 换到 to 的那段表演：按去向排；从休眠醒来不管去哪都先一激灵
    static func move(from: CueBeat, to: CueBeat) -> Move {
        if from == .away, to != .away { return wake }
        return switch to {
        case .resting: settle
        case .hearing: perk
        case .thinking: toss
        case .delegating: windUp
        case .waiting: turnAndHop
        case .done: cheer
        case .failed: snap
        case .away: yawn
        }
    }

    /// 回到没事：先呼一口气往下沉，再像抖水一样左右甩两下（耳朵跟着甩开又折回去），落定时满意地眨一下
    private static let settle = Move(length: 1.1, poses: [
        Pose(0.12, k: 0.2, [.sy: .add(-0.07), .sx: .add(0.04), .ty: .add(2)]),
        Pose(0.3, k: 0.8, [.sy: .add(0.06), .ty: .add(-3), .rot: .at(-8), .earLift: .at(1.1), .earTwist: .at(-24), .ringTilt: .to(14)]),
        Pose(0.46, k: 1, [.rot: .at(7), .earTwist: .at(26), .sy: .add(-0.03), .ringTilt: .to(-8)]),
        Pose(0.62, k: 1, [.rot: .at(-3.5), .earTwist: .at(-12), .earLift: .at(-0.6), .ringTilt: .to(5)]),
        Pose(0.74, k: 1, [.rot: .to(1.5), .earTwist: .to(6)]),
        Pose(0.82, k: 1, [.eyeLength: .at(1.2), .eyeAngle: .at(90), .eyeBend: .at(0)]),
        Pose(0.92, k: 1),
    ])

    /// 在听：一激灵、耳朵"唰"地竖起来抖两下，再整只朝声音探过去，探过头一点再收回
    private static let perk = Move(length: 1, poses: [
        Pose(0.08, k: 0, [.earLift: .at(2.5), .earTwist: .at(-38), .sy: .add(0.07), .sx: .add(-0.03), .ty: .add(-3), .eyeLength: .at(12.5)]),
        Pose(0.16, k: 0, [.earLift: .at(1.9), .earTwist: .at(-4), .eyeLength: .at(12)]),
        Pose(0.25, k: 0.1, [.earTwist: .at(-28)]),
        Pose(0.44, k: 1, [.rot: .to(6), .tx: .to(-4), .gazeX: .at(5), .sy: .add(-0.05), .eyeLength: .at(13.5), .earTwist: .at(-12)]),
        Pose(0.62, k: 1, [.rot: .to(-3), .tx: .to(1)]),
        Pose(0.8, k: 1, [.rot: .to(1)]),
    ])

    /// 在想：往下一蹲把环往上顶，环飞过头顶时翻一下，落到头上过头一点，再晃两下停成光环；眼睛一路跟着环往上看
    private static let toss = Move(length: 1.2, poses: [
        Pose(0.1, k: 0, [.sy: .add(-0.11), .sx: .add(0.06), .ty: .add(2.5), .gazeX: .at(0), .gazeY: .at(-4), .ringY: .add(3), .ringTilt: .add(-4)]),
        Pose(0.26, k: 0.2, [.sy: .add(0.1), .sx: .add(-0.05), .ty: .add(-6), .ringY: .at(4), .ringRadiusX: .at(32), .ringRadiusY: .at(11), .ringTilt: .at(18),
                            .eyeLength: .at(11), .gazeY: .at(-6), .gazeX: .at(0), .earLift: .at(1.6), .leg: .add(-0.3)]),
        Pose(0.42, k: 0.8, [.sy: .add(-0.07), .sx: .add(0.04), .ty: .add(1.5), .ringY: .at(-4), .ringRadiusX: .at(28), .ringRadiusY: .at(3.5), .ringTilt: .at(-24),
                            .gazeY: .at(-7)]),
        Pose(0.6, k: 1, [.ringY: .to(5), .ringRadiusY: .to(1.5), .ringTilt: .to(16), .sy: .add(0.03)]),
        Pose(0.78, k: 1, [.ringY: .to(-2.5), .ringTilt: .to(-9)]),
        Pose(0.96, k: 1, [.ringY: .to(1), .ringTilt: .to(3)]),
    ])

    /// 工作中（把活派出去）：身子往后一拧、环拉到一边蓄力，一甩把整圈环像飞盘一样朝右上抛出去（越飞越小、翻着转），
    /// 再像回旋镖一样飞回来，一把接住：环收过头一点、断开成带缺口的那圈接着转，身子接住时一沉；眼睛一路跟着环
    private static let windUp = Move(length: 1.25, poses: [
        Pose(0.13, k: 0.1, [.sy: .add(-0.1), .sx: .add(0.06), .ty: .add(2), .rot: .add(-8), .tx: .add(-3), .eyeLength: .at(4.5), .gazeX: .at(-3),
                            .ringX: .to(-8), .ringRadiusX: .to(-6), .ringTilt: .add(10), .ringStart: .to(-1)]),
        Pose(0.3, k: 0.4, [.sy: .add(0.08), .sx: .add(-0.04), .ty: .add(-4), .rot: .add(10), .tx: .add(3), .gazeX: .at(4), .gazeY: .at(-3), .legLiftL: .at(4),
                           .ringX: .to(26), .ringY: .to(-30), .ringRadiusX: .to(-22), .ringRadiusY: .to(0), .ringTilt: .at(-28), .ringArc: .at(1), .ringStart: .to(3)]),
        Pose(0.52, k: 0.7, [.rot: .to(2), .gazeX: .at(5), .gazeY: .at(-4), .ringX: .to(37), .ringY: .to(-42), .ringRadiusX: .to(-29), .ringRadiusY: .to(2),
                            .ringTilt: .at(-8), .ringArc: .at(1), .ringStart: .to(5)]),
        Pose(0.76, k: 1, [.sy: .add(-0.09), .sx: .add(0.05), .ty: .add(2), .rot: .to(-3), .ringX: .to(-3), .ringY: .to(3), .ringRadiusX: .to(-3),
                          .ringRadiusY: .to(1), .ringTilt: .to(-6), .ringStart: .to(6), .legLiftR: .at(3)]),
        Pose(0.95, k: 1, [.sy: .add(0.02), .ringX: .to(1), .ringRadiusX: .to(2), .ringY: .to(-1)]),
    ])

    /// 等你：转过来朝你（身子一窄再一宽、眼睛从侧面滑到正中），一蹲蹦起来，落地时回波从脚下荡开，再小弹一下
    private static let turnAndHop = Move(length: 1.3, poses: [
        Pose(0.12, k: 0, [.sx: .add(-0.3), .gazeX: .at(6), .earTwist: .at(22), .rot: .add(-2)]),
        Pose(0.25, k: 0.3, [.sx: .add(0.1), .gazeX: .at(-1), .sy: .add(-0.14), .ty: .add(3), .legLength: .at(6), .echo: .at(0)]),
        Pose(0.44, k: 0.7, [.ty: .to(-16), .sy: .add(0.12), .sx: .add(-0.06), .rot: .to(-5), .legLength: .at(5), .leg: .at(0.8), .earLift: .at(1.8),
                            .eyeLength: .at(14), .earTwist: .at(-16), .echo: .at(0)]),
        Pose(0.6, k: 1, [.ty: .to(4), .sy: .add(-0.13), .sx: .add(0.08), .rot: .to(3), .echo: .at(1), .echoPhase: .at(0.02)]),
        Pose(0.78, k: 1, [.ty: .to(-2), .sy: .add(0.04), .rot: .to(-2)]),
        Pose(0.96, k: 1, [.ty: .to(1), .sy: .add(-0.03)]),
    ])

    /// 做完：一蹲蹦得老高，环掉到脚下变成落脚的那片，欢呼线在最高处炸开；落地压扁、环被压得一圈荡开，再小跳一下落定
    private static let cheer = Move(length: 1.5, poses: [
        Pose(0.14, k: 0.1, [.sy: .add(-0.15), .sx: .add(0.08), .ty: .add(3), .burst: .at(0), .eyeAngle: .to(0), .eyeBend: .to(0),
                            .eyeSharp: .to(0)]),
        Pose(0.38, k: 0.9, [.ty: .to(-24), .sy: .add(0.12), .sx: .add(-0.06), .leg: .at(0.5), .rot: .at(-8), .earLift: .at(1.8), .burst: .at(1.5),
                            .ringY: .to(1), .ringFollow: .at(0), .ringRadiusX: .to(-5), .ringRadiusY: .to(-1.5)]),
        Pose(0.56, k: 1, [.ty: .to(-5), .sy: .add(-0.14), .sx: .add(0.1), .leg: .at(1), .ringRadiusX: .to(9), .ringRadiusY: .to(2), .burst: .at(0.8), .rot: .at(3)]),
        Pose(0.76, k: 1, [.ty: .to(-19), .sy: .add(0.06), .leg: .at(0.7), .rot: .at(5), .burst: .at(1.3), .ringRadiusX: .to(-2)]),
        Pose(0.92, k: 1, [.ty: .to(-7), .sy: .add(-0.08), .sx: .add(0.06), .ringRadiusX: .to(4), .leg: .at(1)]),
        Pose(1.12, k: 1, [.ty: .to(-1.5), .sy: .add(0.02)]),
    ])

    /// 出错：先一愣（眼睛瞪大、耳朵一竖），环"啪"地断开、左半截掉下去荡，整只一震往后一缩再歪过去，耳朵耷拉下来
    private static let snap = Move(length: 1.25, poses: [
        Pose(0.07, k: 0, [.sy: .add(0.05), .sx: .add(-0.03), .eyeLength: .at(14), .eyeAngle: .at(0), .eyeBend: .at(0), .eyeSharp: .at(0), .earLift: .at(1.4),
                          .ringBreak: .at(0), .ringHang: .at(0), .ringTilt: .add(2)]),
        Pose(0.15, k: 0.6, [.ringBreak: .at(0.22), .ringHang: .at(0), .sy: .add(-0.12), .sx: .add(0.06), .tx: .add(-3), .rot: .to(-10)]),
        Pose(0.3, k: 1, [.ringHang: .at(48), .ringBreak: .at(0.15), .rot: .to(7), .skew: .add(-3), .tx: .add(2), .earLift: .to(-0.3), .earTwist: .to(10)]),
        Pose(0.52, k: 1, [.ringHang: .at(-6), .rot: .to(-3), .earTwist: .to(-6)]),
        Pose(0.74, k: 1, [.ringHang: .at(34), .rot: .to(1.5)]),
        Pose(0.96, k: 1, [.ringHang: .at(2)]),
    ])

    /// 休眠：伸个懒腰打哈欠（身子拉长、眼睛挤成一条缝、耳朵竖着晃），再一口气塌下去、腿收起来，环掉到地上弹一下，z 才冒出来
    private static let yawn = Move(length: 1.8, poses: [
        Pose(0.3, k: 0, [.sy: .add(0.12), .sx: .add(-0.07), .ty: .add(-2), .rot: .add(-4), .eyeAngle: .at(90), .eyeBend: .at(1.5), .eyeLength: .at(10),
                         .eyeSharp: .at(0), .earLift: .at(1.2), .earTwist: .at(-10), .gazeY: .at(-2), .ringY: .add(-2)]),
        Pose(0.66, k: 0, [.sy: .add(0.15), .sx: .add(-0.08), .ty: .add(-3), .rot: .add(4), .eyeAngle: .at(90), .eyeBend: .at(1.5), .eyeLength: .at(10),
                          .eyeSharp: .at(0), .earLift: .at(1.5), .earTwist: .at(10), .gazeY: .at(-2), .ringY: .add(-2)]),
        Pose(0.94, k: 0.9, [.sy: .to(-0.1), .sx: .to(0.08), .ty: .to(3), .leg: .at(0), .eyeBend: .to(0), .earLift: .to(-0.2), .earTwist: .to(6),
                            .ringY: .to(4), .ringRadiusX: .to(4), .rot: .at(0), .zees: .at(0)]),
        Pose(1.14, k: 1, [.sy: .to(0.04), .sx: .to(-0.02), .ty: .to(-1), .ringY: .to(-1), .ringRadiusX: .to(-1), .zees: .at(0.3)]),
    ])

    /// 从休眠醒来：一激灵整只弹起来（眼睛瞪圆、耳朵竖直、环跟着蹦回腰上），在空中抖两下，落地一压，再回到去向的样子
    private static let wake = Move(length: 1.15, poses: [
        Pose(0.09, k: 0, [.ty: .at(-12), .sy: .at(1.12), .sx: .at(0.92), .rot: .at(0), .leg: .at(1), .legLength: .at(10), .eyeAngle: .at(0), .eyeBend: .at(0),
                          .eyeSharp: .at(0), .eyeLength: .at(14), .gazeY: .at(0), .gazeX: .at(0), .earLift: .at(2.2), .earTwist: .at(-20), .zees: .at(0),
                          .ringY: .at(58), .ringFollow: .at(1), .ringRadiusX: .at(41), .ringRadiusY: .at(12), .ringTilt: .at(-14)]),
        Pose(0.2, k: 0.1, [.ty: .at(-14), .tx: .add(-2.5), .earTwist: .at(14), .sy: .at(1.1), .sx: .at(0.93), .eyeLength: .at(14), .eyeAngle: .at(0),
                           .eyeBend: .at(0), .eyeSharp: .at(0), .earLift: .at(2), .zees: .at(0), .leg: .at(1), .ringFollow: .at(1), .ringY: .at(58)]),
        Pose(0.3, k: 0.2, [.ty: .at(-13), .tx: .add(2.5), .earTwist: .at(-12), .sy: .at(1.08), .sx: .at(0.94), .eyeLength: .at(13.5), .eyeAngle: .at(0),
                           .eyeBend: .at(0), .eyeSharp: .at(0), .earLift: .at(1.8), .zees: .at(0), .leg: .at(1), .ringFollow: .at(1), .ringY: .at(58)]),
        Pose(0.44, k: 0.85, [.ty: .to(2), .sy: .add(-0.12), .sx: .add(0.08), .zees: .at(0), .leg: .at(1)]),
        Pose(0.62, k: 1, [.sy: .add(0.04)]),
    ])
}
