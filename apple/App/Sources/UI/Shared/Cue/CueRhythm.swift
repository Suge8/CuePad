import Foundation

/// 它歇着、等你时隔多久演一小段、演哪段。眨眼勤一点（隔几秒），大动作稀：头一个来得早，之后越等越久，最多一分钟一个；同一个不连着演两遍。
nonisolated struct CueRhythm: IteratorProtocol {
    let acts: [CueLine.Act]
    private var gap: Double
    private var quiet = 0.0
    private var last: CueLine.Act?

    init?(_ beat: CueBeat) {
        switch beat {
        case .resting: (acts, gap) = ([.hula, .glance, .yawn, .toss, .flick, .copter, .wink], 9)
        case .waiting: (acts, gap) = ([.call, .tap, .glance, .toss, .wink, .hula], 7)
        case .done: (acts, gap) = ([.hop, .twirl], 8)
        case .failed: (acts, gap) = ([.mend, .shiver, .glance], 6)
        case .hearing, .thinking, .delegating, .away: return nil
        }
    }

    mutating func next() -> (wait: Double, act: CueLine.Act)? {
        let wait = Double.random(in: 3...6.5)
        guard quiet + wait < gap else {
            defer { (gap, quiet) = (min(gap * 1.5, 60), 0) }
            let act = last == nil ? acts[0] : acts.filter { $0 != last }.randomElement()!
            last = act
            return (max(gap - quiet, 1), act)
        }
        quiet += wait
        return (wait, .blink)
    }
}
