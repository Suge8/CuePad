import QuartzCore

extension CueRig {
    /// 每拍的常驻动法（第一档）：上身（以腰为锚：呼吸、晃、颠、低头）、黑环、眼睛、手、星光各几条轨。节奏都在这一处。
    /// 画布 200px、y 朝下；转角是弧度，正的是顺时针。克制：一眼分得出拍，但不是表情包。
    struct Manner {
        var upper: [Track]
        var ring: [Track] = []
        var eyes: (Bool) -> [Track] = { _ in [] }
        var blink: Blinking? = Blinking(period: 11.6, at: [2.4, 8.1, 8.42])
        var arm: (Part) -> [Track] = { _ in [] }
        var sparkle: [Track] = []

        static func of(_ beat: CueBeat) -> Manner {
            switch beat {
            case .resting: resting
            case .hearing: hearing
            case .thinking: thinking
            case .delegating: working
            case .waiting: waiting
            case .done: done
            case .failed: failed
            case .away: asleep
            }
        }

        /// 没事：慢而松，呼吸最深的醒着的那一种，上身跟着呼吸很慢地晃，黑环轻晃，手随呼吸轻摆
        static let resting = Manner(
            upper: breath(depth: 0.02, period: 3.6) + [.wave("transform.rotation.z", 0.012, period: 7.2)],
            ring: [.wave("transform.rotation.z", 0.022, period: 4.6), .wave("position.y", 0.9, period: 2.3, phase: 0.75)],
            arm: { part in [.wave("transform.rotation.z", part == .armL ? 0.035 : -0.035, period: 3.6, phase: 0.5)] })

        /// 在听：凑向贴耳那只手（往左前倾），快而小地点两下头、停一下；眼睛睁着不乱看，黑环几乎不动——专心
        static let hearing = Manner(
            upper: [.ease("transform.rotation.z", to: -0.06), .ease("position.x", to: -2),
                    .loop("transform.scale.y", [0, -0.022, 0, -0.022, 0, 0], [0, 0.18, 0.4, 0.58, 0.8, 1.9]),
                    .loop("position.y", [0, 1.2, 0, 1.2, 0, 0], [0, 0.18, 0.4, 0.58, 0.8, 1.9])],
            ring: [.wave("transform.rotation.z", 0.005, period: 4.6)],
            blink: Blinking(period: 7.6, at: [5.1]))

        /// 在想：黑环是主角，绕着身体慢慢摇转（左右挪、上下起落、倾角跟着变，三条差四分之一相位，像呼啦圈）；
        /// 身体慢慢左右晃，眼睛朝上、左右游移；托腮那只手隔一会点两下下巴
        static let thinking = Manner(
            upper: breath(depth: 0.012, period: 3.2) + [.wave("transform.rotation.z", 0.03, period: 4.8)],
            ring: [.wave("position.x", 3.5, period: 2.4), .wave("position.y", 1.6, period: 2.4, phase: 0.25),
                   .wave("transform.rotation.z", 0.05, period: 2.4, phase: 0.25)],
            eyes: { _ in [.ease("position.y", to: -2.5), .wave("position.x", 5, period: 4.8, phase: 0.5)] },
            blink: Blinking(period: 9.6, at: [3.1, 7.3]),
            arm: { part in part == .armL ? [.loop("transform.rotation.z", [0, -0.06, 0, -0.06, 0, 0], [0, 0.12, 0.26, 0.38, 0.52, 2.4])] : [] })

        /// 托管、在干活（搭凉棚）：按固定拍子一颠一颠（每拍 0.7 秒），眼睛左右扫视，身体跟着转向一点；黑环跟着颠、慢半拍
        static let working = Manner(
            upper: [.loop("position.y", [0, 1.8, 0], [0, 0.18, 0.7]), .loop("transform.scale.y", [0, -0.02, 0], [0, 0.18, 0.7]),
                    .loop("transform.rotation.z", [0, -0.025, -0.025, 0.025, 0.025, 0], [0, 0.5, 1.9, 2.6, 4.0, 4.2])],
            ring: [.loop("position.y", [0, 0, 1.4, 0], [0, 0.08, 0.28, 0.7])],
            eyes: { _ in [.loop("position.x", [0, -6, -6, 6, 6, 0], [0, 0.4, 1.9, 2.5, 4.0, 4.2])] },
            arm: { part in part == .armL ? [.loop("transform.rotation.z", [0, 0.03, 0], [0, 0.2, 0.7])] : [] })

        /// 等你（拿着卡片）：卡片朝前递着、上下晃两下（看这里）再停住，隔几秒踮一下脚；幅度封顶，等多久都一样
        static let waiting = Manner(
            upper: breath(depth: 0.014, period: 4.8, peak: 0.4)
                + [.loop("position.y", [0, 0, -3, -3, 0, 0], [0, 2.6, 2.8, 3.1, 3.4, 4.8]), .loop("transform.scale.y", [0, 0, 0.025, 0, 0], [0, 2.6, 2.8, 3.2, 4.8])],
            ring: [.loop("position.y", [0, 0, -1.5, 1.2, 0, 0], [0, 2.65, 2.85, 3.3, 3.6, 4.8])],
            arm: { part in part == .armL ? [.loop("transform.rotation.z", [0, -0.08, 0.02, -0.08, 0.02, 0, 0], [0, 0.22, 0.44, 0.66, 0.88, 1.1, 4.8])] : [] })

        /// 做完：庆祝之后轻快地左右摇（比没事快、比没事欢），一侧一颠；黑环慢半拍跟着甩，举着的手跟着摆，星光一闪一闪
        static let done = Manner(
            upper: [.wave("transform.rotation.z", 0.045, period: 1.6), .wave("position.y", -1.2, period: 0.8, phase: 0.5)],
            ring: [.wave("transform.rotation.z", -0.03, period: 1.6, phase: 0.1)],
            blink: nil,
            arm: { part in [.wave("transform.rotation.z", part == .armL ? 0.07 : -0.07, period: 1.6, phase: 0.1)] },
            sparkle: [.loop("transform.scale.x", [0, 0.25, -0.3, 0.25, 0], [0, 0.3, 0.6, 0.9, 1.2]),
                      .loop("transform.scale.y", [0, 0.25, -0.3, 0.25, 0], [0, 0.3, 0.6, 0.9, 1.2]),
                      .wave("transform.rotation.z", 0.25, period: 2.4)])

        /// 出错：蔫——整只低下去一点、慢慢地呼吸，黑环耷拉着往下沉、斜一点，偶尔摇一下头；眼睛朝下
        static let failed = Manner(
            upper: breath(depth: 0.014, period: 5.2) + [.ease("position.y", to: 2.5, over: 1), .ease("transform.scale.y", to: -0.02, over: 1),
                                                        .loop("transform.rotation.z", [0, 0, -0.035, 0.03, -0.015, 0, 0], [0, 4.2, 4.5, 4.85, 5.15, 5.4, 7.8])],
            ring: [.ease("position.y", to: 3, over: 1.2), .ease("transform.rotation.z", to: 0.035, over: 1.2),
                   .wave("transform.rotation.z", 0.01, period: 5.2, phase: 0.5)],
            eyes: { _ in [.ease("position.y", to: 3, over: 1)] },
            blink: Blinking(period: 7.8, at: [2.2], closed: 0.95))

        /// 离开：睡，又慢又深地呼吸，别的都不动
        static let asleep = Manner(upper: breath(depth: 0.03, period: 5.2), blink: nil)

        /// 呼吸：上身竖着胀、横着略收；peak 是吸满在一圈里的哪儿
        static func breath(depth: Double, period: Double, peak: Double = 0.45) -> [Track] {
            let times = [0, period * peak, period]
            return [.loop("transform.scale.y", [0, depth, 0], times), .loop("transform.scale.x", [0, -depth * 0.45, 0], times)]
        }
    }
}
