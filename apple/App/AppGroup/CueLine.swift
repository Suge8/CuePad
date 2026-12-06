import Foundation

/// 头像 Cue：一张描边的奶白卡片、右上一片折角（耳朵）、一条环、两只眼、短腿，偶尔有手和小记号，整只外面一圈纸色贴边。
/// 这里是它唯一的来源：八拍的参数（`pose`）、常驻动作（`motions`，`live` 是某一刻的参数）、换拍的过渡（`blend`）、按尺寸分档（`Tier`），
/// 画成什么样在 `CueLine+Pieces.swift`。都是纯函数：静止的样子（`CueLineFace`，小组件、灵动岛、减弱动态）照参数直接画，
/// App 里会动的那只（`CueLineRigView`）按时间采样它们、交给渲染服务放。
/// iOS 的启动图（`LaunchStage`）里站着的是没事那拍按 `huge` 档画的一张位图：改了它的样子要重导（`-CuePadLaunchArt`），不然启动屏与开门第一帧接不上。
/// 100×100 的画布、y 朝下、地面 y = `ground`；角度是度。
nonisolated enum CueLine {
    /// 脚踩的那条线（画布单位）
    static let ground = 92.0

    /// 一拍某一刻的全部参数：两拍之间按键逐个插值（`blend`）
    struct Params: Equatable, Sendable {
        enum Key: Int, CaseIterable, Sendable {
            /// 身体：挪、转、横竖缩放、斜切
            case tx, ty, rot, sx, sy, skew
            /// 耳朵（右上那片折角）：立起多少（负的是折着，越负折得越深）、绕折线扭多少
            case earLift, earTwist
            /// 眼：两眼间距的一半、高度，视线偏多少，一笔的长、转角、弯度、折成尖的程度，左右眼各自的大小
            case eyeGap, eyeY, gazeX, gazeY, eyeLength, eyeAngle, eyeBend, eyeSharp, eyeScaleL, eyeScaleR
            /// 眉（只左边一道）：露出多少、高度、长、转角、弯度
            case browShown, browY, browLength, browAngle, browBend
            /// 环：环心、两个半径、倾角，出错时断口的半宽与吊着那截垂下多少，露出几圈、从哪起（工作中的缺口），跟着身体挪多少
            case ringX, ringY, ringRadiusX, ringRadiusY, ringTilt, ringBreak, ringHang, ringArc, ringStart, ringFollow
            /// 腿：露出多少、长、间距的一半、左右各抬多少、往外撇多少
            case leg, legLength, legGap, legLiftL, legLiftR, legSplay
            /// 手：露出多少、上臂与前臂的角度，臂长
            case armL, armLAngle, armLForearm, armR, armRAngle, armRForearm, armLength
            /// 小记号各自露出多少、走到哪：z（休眠）、欢呼线（做完）、声波（在听）、回波（等你）
            case zees, zeesPhase, burst, burstPhase, waves, wavesPhase, echo, echoPhase
        }

        var values: [Double]

        subscript(_ key: Key) -> Double {
            get { values[key.rawValue] }
            set { values[key.rawValue] = newValue }
        }

        static let base: Params = {
            var p = Params(values: Array(repeating: 0, count: Key.allCases.count))
            let pairs: [(Key, Double)] = [
                (.sx, 1), (.sy, 1), (.earLift, -0.8),
                (.eyeGap, 11.5), (.eyeY, -33), (.eyeLength, 9), (.eyeScaleL, 1), (.eyeScaleR, 1),
                (.browY, -50), (.browLength, 11), (.browAngle, -12), (.browBend, 2),
                (.ringX, 50), (.ringY, 57), (.ringRadiusX, 41), (.ringRadiusY, 10), (.ringTilt, -10), (.ringArc, 1), (.ringFollow, 1),
                (.leg, 1), (.legLength, 8), (.legGap, 11),
                (.armLAngle, 160), (.armLForearm, 100), (.armRAngle, 20), (.armRForearm, 80), (.armLength, 16),
            ]
            for (key, value) in pairs { p[key] = value }
            return p
        }()

        func mixed(with other: Params, by k: Double) -> Params {
            Params(values: zip(values, other.values).map { $0 + ($1 - $0) * k })
        }
    }

    /// 每拍的静止参数
    static func pose(_ beat: CueBeat) -> Params {
        var p = Params.base
        let pairs: [(Params.Key, Double)] = switch beat {
        case .resting: []
        case .hearing: [(.rot, 8), (.tx, -6), (.earLift, 1.5), (.earTwist, -18), (.gazeX, 3.5), (.gazeY, -1), (.eyeLength, 11), (.ringTilt, -4), (.ringY, 58), (.waves, 1)]
        case .thinking: [(.sy, 0.92), (.gazeX, -2.5), (.gazeY, -4.5), (.eyeLength, 8), (.eyeScaleL, 0.85), (.browShown, 1), (.browY, -55), (.browLength, 10), (.browAngle, -6), (.browBend, 1),
                         (.ringX, 50), (.ringY, 15), (.ringRadiusX, 27), (.ringRadiusY, 6.5), (.ringTilt, -6), (.ringFollow, 1)]
        case .delegating: [(.sx, 1.05), (.sy, 0.95), (.gazeY, 3), (.eyeLength, 4), (.ringRadiusX, 47), (.ringRadiusY, 9), (.ringTilt, 0), (.ringY, 59), (.ringArc, 0.7), (.ringStart, 0.3)]
        case .waiting: [(.rot, -9), (.tx, 4), (.ty, -3), (.legLength, 11), (.eyeLength, 12), (.gazeX, -2), (.armL, 1), (.armLAngle, 150), (.armLForearm, 80), (.ringTilt, 10),
                        (.ringY, 60), (.earLift, -0.2), (.echo, 1)]
        case .done: [(.ty, -13), (.eyeAngle, 90), (.eyeLength, 11), (.eyeBend, 4.5), (.eyeSharp, 0.6), (.armL, 1), (.armR, 1), (.armLAngle, 165), (.armLForearm, 120),
                     (.armRAngle, 15), (.armRForearm, 60), (.legLength, 8), (.ringY, 89), (.ringRadiusX, 38), (.ringRadiusY, 5.5), (.ringTilt, 0), (.ringFollow, 0), (.burst, 1), (.earLift, 1)]
        case .failed: [(.rot, 6), (.skew, -5), (.sy, 0.95), (.eyeLength, 9), (.eyeBend, 3.8), (.eyeSharp, 1), (.eyeGap, 12), (.ringBreak, 0.13), (.ringHang, 14), (.ringY, 61),
                       (.ringTilt, -3), (.earLift, -1.3), (.earTwist, 24), (.legSplay, 3)]
        case .away: [(.sx, 1.14), (.sy, 0.78), (.ty, 8), (.leg, 0), (.eyeAngle, 90), (.eyeLength, 11), (.eyeBend, -3.5), (.gazeY, 3), (.ringY, 88), (.ringRadiusX, 44), (.ringRadiusY, 7),
                     (.ringTilt, 0), (.ringFollow, 0), (.zees, 1), (.earLift, -1.3), (.earTwist, 24)]
        }
        for (key, value) in pairs { p[key] = value }
        return p
    }

    /// 静止时取的那一刻（这拍的动作最好认的时候）：小组件、灵动岛与减弱动态画它，会动的那只也从这一刻起放
    static func still(_ beat: CueBeat) -> Double {
        switch beat {
        case .resting, .done, .failed: 0
        case .hearing: 0.3
        case .thinking: 0.4
        case .delegating: 0.12
        case .waiting: 0.55
        case .away: 0.6
        }
    }

    /// blinking 为假：这一刻不眨（整只在做反应时，`CueLine+Stir`）
    static func live(_ beat: CueBeat, _ t: Double, blinking: Bool = true) -> Params {
        var p = pose(beat)
        for motion in motions(beat) where blinking || !motion.blinks { motion.apply(&p, t) }
        return p
    }

    static func still(of beat: CueBeat) -> Params { live(beat, still(beat)) }

    /// 只给开门用（`CueOpening`）：从启动屏上站着的那张（没事那拍静止）起跳，两只手举起来、耳朵竖起、腿收一点；颜色仍是没事那拍的
    static let leap: Params = {
        var p = still(of: .resting)
        let pairs: [(Params.Key, Double)] = [
            (.armL, 1), (.armR, 1), (.armLAngle, 150), (.armLForearm, 115), (.armRAngle, 30), (.armRForearm, 65), (.earLift, 1.2), (.legLength, 6),
        ]
        for (key, value) in pairs { p[key] = value }
        return p
    }()

    // MARK: 换拍：先压一下再弹起，耳朵竖一下抖一下；环的新颜色从前中点往两边跑开（`sweep`）。进做完另有落地跳两下（`CueLine+Stir` 的 entry）

    static let transition = 0.75

    /// 换拍进行到 s 秒时环上新颜色占到哪：离前中点（环上参数 π/2）这么远（弧度）以内是新颜色；nil 是整圈都新了
    static func sweep(_ s: Double) -> Double? {
        let u = s / transition
        return u >= 0.62 ? nil : max(0, (u - 0.15) / 0.45) * .pi * 1.05
    }

    static func blend(_ a: Params, _ b: Params, _ u: Double) -> Params {
        var q = a.mixed(with: b, by: easeBack((u - 0.18) / 0.82))
        let squash = u < 0.36 ? sin(u / 0.36 * .pi) : 0
        q[.sy] *= 1 - 0.14 * squash
        q[.sx] *= 1 + 0.07 * squash
        q[.ty] += 3 * squash
        let perk = u < 0.6 ? sin(u / 0.6 * .pi) : 0
        q[.earLift] += (1.7 - q[.earLift]) * perk
        q[.earTwist] += 22 * sin(u * 5 * tau) * perk
        return q
    }

    private static func easeBack(_ u: Double) -> Double {
        let c = 1.7, u = min(1, max(0, u))
        return 1 + (c + 1) * pow(u - 1, 3) + c * pow(u - 1, 2)
    }

    // MARK: 尺寸分档

    /// 按画出来的边长（pt）分五档：越小线越粗、画得越少
    enum Tier: Hashable, Sendable {
        /// 文字里的 16pt：不画腿、手、小记号，取景只框到头
        case tiny
        /// 行里、底栏的 32pt
        case small
        /// 48、64pt
        case medium
        /// 92、112pt：小记号成双
        case large
        /// Cue 页天空上、开门时的全身像（150pt 起）：同一套线照这么大放，线会粗得像描了黑边，线宽、贴边按比例收细
        case huge

        init(side: CGFloat) {
            self = switch side {
            case 150...: .huge
            case 80...: .large
            case 40...: .medium
            case 24...: .small
            default: .tiny
            }
        }

        /// 线宽、贴边宽（画布单位），小记号几个（0 是不画腿、手、小记号），取景。
        /// 身体与环占画布的 0…100；取景四边多留几格：举着的手、荡开的回波、z 会画到外面，放头像的位置大多贴着容器的边
        private var spec: (width: Double, casing: Double, full: Int, view: CGRect) {
            switch self {
            case .huge: (4, 1.9, 2, CGRect(x: -6, y: -6, width: 112, height: 112))
            case .large: (6.2, 2.6, 2, CGRect(x: -6, y: -6, width: 112, height: 112))
            case .medium: (7, 2.8, 1, CGRect(x: -5, y: -5, width: 110, height: 110))
            case .small: (8, 3, 1, CGRect(x: -4, y: -4, width: 108, height: 108))
            case .tiny: (10, 3.2, 0, CGRect(x: 7, y: 5, width: 86, height: 86))
            }
        }

        var width: Double { spec.width }
        var casing: Double { spec.casing }
        var full: Int { spec.full }
        var view: CGRect { spec.view }

        /// 脚踩的线在取景里的高度（占边长）：把全身像的脚摆到云面、字顶上
        var ground: CGFloat { (CueLine.ground - view.minY) / view.height }

        /// 小的两档常驻动作只放刚体变换与眨眼：腿、眉、环都不烘路径，伸缩靠缩放
        var rigid: Bool { self == .small || self == .tiny }

        /// 眼、手、小记号用的细一档的线
        var fine: Double { width * (self == .tiny ? 0.9 : 0.75) }
        var eye: Double { fine * (self == .tiny ? 1.15 : 1.3) }
    }

    static let tau = 2 * Double.pi
}
