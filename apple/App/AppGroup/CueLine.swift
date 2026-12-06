import Foundation

/// 头像 Cue：一张描边的奶白卡片、右上一片折角（耳朵）、一条环、两只眼、短腿，偶尔有手和小记号，整只外面一圈纸色贴边。
/// 这里是它唯一的来源：八拍的参数（`pose`）、常驻动作（`motions`，`live` 是某一刻的参数）、换拍的过渡（`blend`）、按尺寸分档（`Tier`），
/// 画成什么样在 `CueLine+Pieces.swift`。都是纯函数：静止的样子（`CueLineFace`，小组件、灵动岛、减弱动态）照参数直接画，
/// App 里会动的那只（`CueLineRigView`）按时间采样它们、交给渲染服务放。
/// iOS 的启动图（`LaunchStage`）里站着的是没事那拍画成的一张位图：改了它的样子要重导（`-CuePadLaunchArt`），不然启动屏与开门第一帧接不上。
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
            /// 眼：两眼间距的一半、高度，视线偏多少，一笔的长、转角、弯度、折成尖的程度，左右眼各自的大小，
            /// 右眼眨成一道向上拱的弧（0 睁着，1 闭成弧；哪一拍的静止值都不用，给插图与动作）
            case eyeGap, eyeY, gazeX, gazeY, eyeLength, eyeAngle, eyeBend, eyeSharp, eyeScaleL, eyeScaleR, winkR
            /// 眉（只左边一道）：露出多少、高度、长、转角、弯度
            case browShown, browY, browLength, browAngle, browBend
            /// 环：环心、两个半径、倾角，出错时断口的半宽与吊着那截垂下多少，露出几圈、从哪起（工作中的缺口），跟着身体挪多少
            case ringX, ringY, ringRadiusX, ringRadiusY, ringTilt, ringBreak, ringHang, ringArc, ringStart, ringFollow
            /// 腿：露出多少、长、间距的一半、左右各抬多少、往外撇多少
            case leg, legLength, legGap, legLiftL, legLiftR, legSplay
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
                (.sx, 1), (.sy, 1), (.earLift, -0.65),
                (.eyeGap, 13), (.eyeY, -30), (.eyeLength, 9), (.eyeScaleL, 1), (.eyeScaleR, 1),
                (.browY, -47), (.browLength, 11), (.browAngle, -12), (.browBend, 2),
                (.ringX, 50), (.ringY, 57), (.ringRadiusX, 41), (.ringRadiusY, 10), (.ringTilt, -10), (.ringArc, 1), (.ringFollow, 1),
                (.leg, 1), (.legLength, 8), (.legGap, 11),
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
        case .resting: [(.eyeY, -32)]
        case .hearing: [(.rot, 8), (.tx, -6), (.earLift, 1.5), (.earTwist, -18), (.gazeX, 3.5), (.gazeY, -1), (.eyeLength, 11), (.ringTilt, 1), (.ringY, 65), (.waves, 1)]
        case .thinking: [(.sy, 0.97), (.earLift, -0.4), (.gazeX, -2.5), (.gazeY, -3.5), (.eyeLength, 8), (.eyeScaleL, 0.85), (.browShown, 1), (.browY, -52), (.browLength, 12), (.browAngle, -6), (.browBend, 1),
                         (.ringX, 50), (.ringY, 15), (.ringRadiusX, 27), (.ringRadiusY, 6.5), (.ringTilt, -6), (.ringFollow, 1)]
        case .delegating: [(.sx, 1.05), (.sy, 0.95), (.gazeY, 1), (.eyeLength, 4), (.ringRadiusX, 47), (.ringRadiusY, 9), (.ringTilt, 0), (.ringY, 65), (.ringArc, 0.7), (.ringStart, 0.3)]
        case .waiting: [(.rot, -9), (.tx, 4), (.ty, -3), (.legLength, 11), (.eyeLength, 12), (.gazeX, -2), (.ringTilt, 10),
                        (.ringY, 64), (.earLift, -0.2), (.echo, 1)]
        case .done: [(.ty, -13), (.eyeAngle, 90), (.eyeLength, 13), (.eyeBend, 5.5), (.eyeSharp, 0.6), (.legLength, 8), (.ringY, 89), (.ringRadiusX, 38), (.ringRadiusY, 5.5), (.ringTilt, 0), (.ringFollow, 0), (.burst, 1), (.earLift, 1)]
        case .failed: [(.rot, 6), (.skew, -5), (.sy, 0.95), (.eyeLength, 10), (.eyeBend, 4.2), (.eyeSharp, 1), (.eyeGap, 13.5), (.ringBreak, 0.13), (.ringHang, 14), (.ringY, 66),
                       (.ringTilt, 2), (.earLift, -1.3), (.earTwist, 24), (.legSplay, 3)]
        case .away: [(.sx, 1.14), (.sy, 0.78), (.ty, 8), (.leg, 0), (.eyeAngle, 90), (.eyeLength, 13), (.eyeBend, -4), (.gazeY, 3), (.ringY, 88), (.ringRadiusX, 44), (.ringRadiusY, 7),
                     (.ringTilt, 0), (.ringFollow, 0), (.zees, 1), (.earLift, -1.3), (.earTwist, 24)]
        }
        for (key, value) in pairs { p[key] = value }
        return p
    }

    /// 静止时取的那一刻（这拍的动作最好认的时候）：小组件、灵动岛与减弱动态画它，会动的那只也从这一刻起放
    static func still(_ beat: CueBeat) -> Double {
        switch beat {
        case .done, .failed: 0
        case .resting: 0.6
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

    /// 只给开门用（`CueOpening`）：从启动屏上站着的那张（没事那拍静止）起跳，身子拉长一点、耳朵竖起、腿收起来；颜色仍是没事那拍的
    static let leap: Params = {
        var p = still(of: .resting)
        p[.sx] *= 0.96
        p[.sy] *= 1.06
        p[.earLift] = 1.2
        p[.legLength] = 5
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

    /// 按画出来的边长（pt）分四档：越小线越粗、画得越少
    enum Tier: Hashable, Sendable {
        /// 文字里的 16pt：不画腿、小记号，取景只框到头
        case tiny
        /// 行里、底栏的 32pt
        case small
        /// 48、64pt
        case medium
        /// 92pt 起，到 Cue 页天空上、开门时 200pt 的全身像：小记号成双
        case large

        init(side: CGFloat) {
            self = switch side {
            case 80...: .large
            case 40...: .medium
            case 24...: .small
            default: .tiny
            }
        }

        /// 线宽、贴边宽（画布单位），小记号几个（0 是不画腿、小记号），取景。
        /// 身体与环占画布的 0…100；取景四边多留几格：荡开的回波、欢呼线、z 会画到外面，放头像的位置大多贴着容器的边
        private var spec: (width: Double, casing: Double, full: Int, view: CGRect) {
            switch self {
            case .large: (7, 2.8, 2, CGRect(x: -6, y: -6, width: 112, height: 112))
            case .medium: (7, 2.8, 1, CGRect(x: -5, y: -5, width: 110, height: 110))
            case .small: (8, 3, 1, CGRect(x: -4, y: -4, width: 108, height: 108))
            case .tiny: (9, 3.2, 0, CGRect(x: 10, y: 9, width: 80, height: 80))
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

        /// 眼、眉、小记号用的细一档的线
        var fine: Double { width * (self == .tiny ? 0.9 : 0.75) }
        var eye: Double { fine * (icon ? 1.3 : 1.43) }
        var ring: Double { width * (icon ? 1.15 : 1) }

        /// 16pt 画得像图标：睁着的眼放大、往上挪开环，环粗一点、往卡片收紧（画布上以 (50, 64) 为中心缩放），取景跟着收紧；
        /// 折着的耳朵只留切角、不画那片折角（挤着右眼）
        var icon: Bool { self == .tiny }
        var eyeScale: Double { icon ? 1.3 : 1 }
        var eyeLift: Double { icon ? -5 : 0 }
        var hug: Double { icon ? 0.85 : 1 }
    }

    static let tau = 2 * Double.pi
}
