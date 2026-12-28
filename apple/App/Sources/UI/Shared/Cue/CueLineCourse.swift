import Foundation

/// 会动的那只头像某一刻（按它自己的钟，`CueLineRigView.Host.now`）该是什么样：拍怎么一路换过来（`Leg`）加上正在做的反应。
/// 换拍从此刻的样子起（中途再换也是），所以 `Leg` 一层套一层；动完了的那层收成常驻（`settled`）。
/// 常驻那段的相位与 `CueLineRigView` 挂的循环同一个算法：从 since 那一刻起、从这拍静止的那一刻（`CueLine.still`）放。
nonisolated struct CueLineCourse {
    indirect enum Leg: Sendable {
        case steady(CueBeat, since: Double)
        case change(from: Leg, to: CueBeat, at: Double)

        var beat: CueBeat {
            switch self {
            case .steady(let beat, _), .change(_, let beat, _): beat
            }
        }

        /// 常驻那段从哪一刻起算
        var since: Double {
            switch self {
            case .steady(_, let since), .change(_, _, let since): since
            }
        }

        /// 这一拍（自己或换过来之前那几拍里最近的一次）的常驻那段从哪一刻起算
        func since(of beat: CueBeat) -> Double? {
            if self.beat == beat { return since }
            guard case .change(let from, _, _) = self else { return nil }
            return from.since(of: beat)
        }

        var end: Double {
            switch self {
            case .steady: -.infinity
            case .change(let from, let beat, let at): at + CueLine.move(from: from.beat, to: beat).length
            }
        }

        func params(_ t: Double, blinking: Bool, reach: Double) -> CueLine.Params {
            let to = CueLine.live(beat, CueLine.still(beat) + t - since, blinking: blinking)
            guard case .change(let from, let beat, let at) = self else { return to }
            let move = CueLine.move(from: from.beat, to: beat), s = t - at
            return s < move.length ? CueLine.perform(move, s, from: from.params(t, blinking: false, reach: reach), to: to, reach: reach) : to
        }

        func settled(at t: Double) -> Leg {
            guard case .change(let from, let beat, let at) = self else { return self }
            return t >= end ? .steady(beat, since: at) : .change(from: from.settled(at: t), to: beat, at: at)
        }

        /// 环此刻的颜色：old 是旧拍，new 是新拍，sweep 见 `CueLine.sweep`（nil 是整圈新色）
        func ring(_ t: Double) -> (old: CueBeat, new: CueBeat, sweep: Double?) {
            guard case .change(let from, let beat, let at) = self, let sweep = CueLine.sweep(t - at) else { return (beat, beat, nil) }
            return (from.beat, beat, sweep)
        }
    }

    struct Reaction {
        let at: Double
        let level: Double
    }

    private(set) var leg: Leg
    private(set) var reactions: [CueLine.Stir: Reaction] = [:]

    init(_ beat: CueBeat, since: Double) { leg = .steady(beat, since: since) }

    var end: Double {
        reactions.map { $0.value.at + CueLine.length($0.key) }.reduce(leg.end, max)
    }

    func params(_ t: Double, tier: CueLine.Tier) -> CueLine.Params {
        let hushed = reactions.contains { t >= $0.value.at && t < $0.value.at + CueLine.hush($0.key) }
        var p = leg.params(t, blinking: !hushed, reach: CueLine.reach(tier))
        for (stir, reaction) in reactions where t >= reaction.at && t < reaction.at + CueLine.length(stir) {
            CueLine.stir(stir, t - reaction.at, from: reaction.level, &p)
        }
        return p
    }

    mutating func change(to beat: CueBeat, at t: Double) {
        leg = .change(from: leg.settled(at: t), to: beat, at: t)
    }

    /// 返回 false：这一下不用重采（接着打字，上一次凑过去还没到该重新数的时候）
    mutating func react(_ stir: CueLine.Stir, at t: Double) -> Bool {
        reactions = reactions.filter { t < $0.value.at + CueLine.length($0.key) }
        var level = 0.0
        if stir == .typed, let typing = reactions[.typed] {
            guard t - typing.at >= CueLine.Typing.refresh else { return false }
            level = CueLine.typing(t - typing.at, from: typing.level)
        }
        reactions[stir] = Reaction(at: t, level: level)
        return true
    }
}
