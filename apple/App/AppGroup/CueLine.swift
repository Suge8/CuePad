import Foundation

/// 头像 Cue：一张描边的奶白卡片、右上一片折角（耳朵）、一条环、两只眼、短腿，偶尔有手和小记号，整只外面一圈纸色贴边。
/// 这里是它唯一的来源：八拍的参数（`pose`）、常驻动作（`motions`，`live` 是某一刻的参数）、换拍的过渡（`blend`）、按尺寸分档（`Tier`），
/// 画成什么样在 `CueLine+Pieces.swift`。都是纯函数：静止的样子（`CueLineFace`，小组件、灵动岛、减弱动态）照参数直接画，
/// App 里会动的那只（`CueLineRigView`）按时间采样它们、交给渲染服务放。
/// 100×100 的画布、y 朝下、地面 y = 92；角度是度。
nonisolated enum CueLine {
    /// 一拍某一刻的全部参数：两拍之间按键逐个插值（`blend`）
    struct Params: Equatable, Sendable {
        enum Key: Int, CaseIterable, Sendable {
            case tx, ty, rot, sx, sy, skew
            case k, tw
            case eGap, eY, gx, gy, eLen, eAng, eBend, eSharp, eLm, eRm
            case bL, bY, bLen, bAng, bBend
            case rCx, rCy, rRx, rRy, rRot, rGap, rHang, rArc, rStart, att
            case leg, legLen, legGap, legL, legR, splay
            case armL, armLAng, armLFore, armR, armRAng, armRFore, armLen
            case z, zPh, burst, burstPh, wv, wvPh, echo, echoPh
            /// 整只的不透明度（离开时半透明），按整只叠成一张再淡
            case alpha
        }

        var values: [Double]

        subscript(_ key: Key) -> Double {
            get { values[key.rawValue] }
            set { values[key.rawValue] = newValue }
        }

        static let base: Params = {
            var p = Params(values: Array(repeating: 0, count: Key.allCases.count))
            let pairs: [(Key, Double)] = [
                (.sx, 1), (.sy, 1), (.k, -0.8), (.alpha, 1),
                (.eGap, 11.5), (.eY, -33), (.eLen, 9), (.eLm, 1), (.eRm, 1),
                (.bY, -50), (.bLen, 11), (.bAng, -12), (.bBend, 2),
                (.rCx, 50), (.rCy, 57), (.rRx, 41), (.rRy, 10), (.rRot, -10), (.rArc, 1), (.att, 1),
                (.leg, 1), (.legLen, 8), (.legGap, 11),
                (.armLAng, 160), (.armLFore, 100), (.armRAng, 20), (.armRFore, 80), (.armLen, 16),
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
        case .hearing: [(.rot, 8), (.tx, -6), (.k, 1.5), (.tw, -18), (.gx, 3.5), (.gy, -1), (.eLen, 11), (.rRot, -4), (.rCy, 58), (.wv, 1)]
        case .thinking: [(.sy, 0.92), (.gx, -2.5), (.gy, -4.5), (.eLen, 8), (.eLm, 0.85), (.bL, 1), (.bY, -55), (.bLen, 10), (.bAng, -6), (.bBend, 1),
                         (.rCx, 50), (.rCy, 15), (.rRx, 27), (.rRy, 6.5), (.rRot, -6), (.att, 1)]
        case .delegating: [(.sx, 1.05), (.sy, 0.95), (.gy, 3), (.eLen, 4), (.rRx, 47), (.rRy, 9), (.rRot, 0), (.rCy, 59), (.rArc, 0.7), (.rStart, 0.3)]
        case .waiting: [(.rot, -9), (.tx, 4), (.ty, -3), (.legLen, 11), (.eLen, 12), (.gx, -2), (.armL, 1), (.armLAng, 165), (.armLFore, 100), (.rRot, 10),
                        (.rCy, 60), (.k, -0.2), (.echo, 1)]
        case .done: [(.ty, -13), (.eAng, 90), (.eLen, 11), (.eBend, 4.5), (.eSharp, 0.6), (.armL, 1), (.armR, 1), (.armLAng, 165), (.armLFore, 120),
                     (.armRAng, 15), (.armRFore, 60), (.legLen, 8), (.rCy, 89), (.rRx, 38), (.rRy, 5.5), (.rRot, 0), (.att, 0), (.burst, 1), (.k, 1)]
        case .failed: [(.rot, 6), (.skew, -5), (.sy, 0.95), (.eLen, 9), (.eBend, 3.8), (.eSharp, 1), (.eGap, 12), (.rGap, 0.13), (.rHang, 14), (.rCy, 61),
                       (.rRot, -3), (.k, -1.3), (.tw, 24), (.splay, 3)]
        case .away: [(.alpha, faded), (.sx, 1.14), (.sy, 0.78), (.ty, 8), (.leg, 0), (.eAng, 90), (.eLen, 11), (.eBend, -3.5), (.gy, 3), (.rCy, 88), (.rRx, 44), (.rRy, 7),
                     (.rRot, 0), (.att, 0), (.z, 1), (.k, -1.3), (.tw, 24)]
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

    /// 离开（`CueBeat.faded`）时整只的不透明度；锁屏与灵动岛展开时的全身像也照它淡
    static let faded = 0.5

    /// blinking 为假：这一刻不眨（整只在做反应时，`CueLine+Stir`）
    static func live(_ beat: CueBeat, _ t: Double, blinking: Bool = true) -> Params {
        var p = pose(beat)
        for motion in motions(beat) where blinking || !motion.blinks { motion.apply(&p, t) }
        return p
    }

    static func still(of beat: CueBeat) -> Params { live(beat, still(beat)) }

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
        q[.k] += (1.7 - q[.k]) * perk
        q[.tw] += 22 * sin(u * 5 * tau) * perk
        return q
    }

    private static func easeBack(_ u: Double) -> Double {
        let c = 1.7, u = min(1, max(0, u))
        return 1 + (c + 1) * pow(u - 1, 3) + c * pow(u - 1, 2)
    }

    // MARK: 尺寸分档

    /// 按画出来的边长（pt）分四档：越小线越粗、画得越少
    enum Tier: Hashable, Sendable {
        /// 文字里的 16pt：不画腿、手、小记号，取景只框到头
        case tiny
        /// 行里、底栏的 32pt
        case small
        /// 48、64pt
        case medium
        /// 92、112pt：小记号成双
        case large

        init(side: CGFloat) {
            self = switch side {
            case 80...: .large
            case 40...: .medium
            case 24...: .small
            default: .tiny
            }
        }

        /// 线宽、贴边宽（画布单位），小记号几个（0 是不画腿、手、小记号），取景
        private var spec: (width: Double, casing: Double, full: Int, view: CGRect) {
            switch self {
            case .large: (6.2, 2.6, 2, CGRect(x: 0, y: 0, width: 100, height: 100))
            case .medium: (7, 2.8, 1, CGRect(x: 1, y: 1, width: 98, height: 98))
            case .small: (8, 3, 1, CGRect(x: 2, y: 2, width: 96, height: 96))
            case .tiny: (10, 3.2, 0, CGRect(x: 7, y: 5, width: 86, height: 86))
            }
        }

        var width: Double { spec.width }
        var casing: Double { spec.casing }
        var full: Int { spec.full }
        var view: CGRect { spec.view }

        /// 小的两档常驻动作只放刚体变换与眨眼：腿、眉、环都不烘路径，伸缩靠缩放
        var rigid: Bool { self == .small || self == .tiny }

        /// 眼、手、小记号用的细一档的线
        var fine: Double { width * (self == .tiny ? 0.9 : 0.75) }
        var eye: Double { fine * (self == .tiny ? 1.15 : 1.3) }
    }

    static let tau = 2 * Double.pi
}
