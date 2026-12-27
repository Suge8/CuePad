import CueStore
import Observation
import QuartzCore
import SwiftUI

/// 在跑的那几件，一件一颗绕着 Cue 转。各颗此刻在哪由这里按时刻算：画的（`CueOrbitView`，交给渲染服务放）、点得中的（`CueRest`）用的是同一个式子、同一个钟，不互相量。
/// 有谁照名牌上"几件工作中"的那份数（`CueNow`），不另数。指针停在一颗上时整圈停下。
@Observable final class CueOrbit {
    struct Moon: Identifiable, Equatable {
        let id: UUID
        var name: String
        var project: Project?
        /// 在圈上排第几成
        fileprivate(set) var place: Slide
        /// 在不在圈上：1 在，0 在圈外（正飞来，或已经飞走）
        fileprivate(set) var here: Slide
        /// 指针停着时大一圈
        fileprivate(set) var raised = Slide(at: 0)

        var leaving: Bool { here.to == 0 }
        func settled(at time: Double) -> Bool { place.settled(at: time) && here.settled(at: time) && raised.settled(at: time) }
    }

    /// 从一处挪到另一处，中途改去别处从此刻的位置接着走
    struct Slide: Equatable {
        private(set) var from: Double
        private(set) var to: Double
        private var since: Double

        init(at value: Double) { (from, to, since) = (value, value, -.infinity) }

        func at(_ time: Double) -> Double { settled(at: time) ? to : from + Motion.Spring.travel.value(target: to - from, time: time - since) }
        func settled(at time: Double) -> Bool { time - since >= Self.length }

        fileprivate mutating func go(to next: Double, at time: Double, moves: Bool) {
            guard moves else { return self = Slide(at: next) }
            guard next != to else { return }
            (from, to, since) = (at(time), next, time)
        }

        static let length = Motion.Spring.travel.settlingDuration
    }

    /// 只管转：停着时不走，再走时接着停下的那一刻。来去、让位、大一圈照真的时刻（`CACurrentMediaTime`），停着也走完
    struct Clock: Equatable {
        var frozen: Double?
        var lost = 0.0

        func turned(at time: Double) -> Double { frozen ?? time - lost }
    }

    private(set) var moons: [Moon] = []
    /// 指针停着哪颗、圈停在哪一刻
    private var stop: (moon: UUID, at: Double)?
    /// 一共停掉了多久
    private var lost = 0.0

    var pointed: Moon? { moons.first { $0.id == stop?.moon } }
    /// 减弱动态效果、省电时停在一个样子上
    var clock: Clock { Motion.loops ? Clock(frozen: stop?.at, lost: lost) : Clock(frozen: 1) }

    struct Work: Equatable {
        let id: UUID
        let name: String
        let project: Project?
    }

    /// 只有来的、走的那颗飞，留着的平滑让位：相互的先后不变，新来的排在末尾。
    func follow(_ works: [Work], moves: Bool) {
        let now = CACurrentMediaTime(), moves = moves && Motion.loops, wanted = Dictionary(uniqueKeysWithValues: works.map { ($0.id, $0) })
        let known = moons.filter { wanted[$0.id] != nil }, first = known.first?.place.to ?? 0
        let fresh = works.filter { work in !known.contains { $0.id == work.id } }
        let ring = known + fresh.map { Moon(id: $0.id, name: $0.name, project: $0.project, place: Slide(at: 0), here: Slide(at: 0)) }
        let gone = moves ? moons.filter { wanted[$0.id] == nil && !($0.leaving && $0.here.settled(at: now)) } : []
        moons = ring.enumerated().map { index, moon in
            var moon = moon
            if let work = wanted[moon.id] { (moon.name, moon.project) = (work.name, work.project) }
            moon.place.go(to: first + Double(index) / Double(ring.count), at: now, moves: moves && index < known.count)
            moon.here.go(to: 1, at: now, moves: moves)
            return moon
        } + gone.map { moon in
            var moon = moon
            moon.here.go(to: 0, at: now, moves: true)
            return moon
        }
        if let stop, wanted[stop.moon] == nil { point(at: nil) }
    }

    /// 指针挪到这一颗上、离开了
    func point(at moon: Moon?) {
        guard moon?.id != stop?.moon else { return }
        let now = CACurrentMediaTime()
        if let stop, moon == nil { lost = now - stop.at }
        stop = moon.map { ($0.id, stop?.at ?? now - lost) }
        for index in moons.indices { moons[index].raised.go(to: moons[index].id == moon?.id ? 1 : 0, at: now, moves: Motion.loops) }
    }

    /// 这一点上是哪颗。转到 Cue 身后、被它挡着的不算。
    func moon(at point: CGPoint, in size: CGSize) -> Moon? {
        let now = CACurrentMediaTime(), clock = clock
        return moons.filter { !$0.leaving }.map { ($0, Track.spot($0, clock, at: now, in: size)) }
            .filter { _, spot in !spot.hidden(in: size) && hypot(spot.point.x - point.x, spot.point.y - point.y) <= Self.reach }
            .min { hypot($0.1.point.x - point.x, $0.1.point.y - point.y) < hypot($1.1.point.x - point.x, $1.1.point.y - point.y) }?.0
    }

    static let side: CGFloat = 38
    /// 点得中的半径
    private static let reach: CGFloat = 26

    /// 圈连同最外那颗比 Cue 那一格每边宽出多少
    static func overhang(_ side: CGFloat) -> CGFloat { (Track.reach.width - 0.5) * side + reach }
    /// 这么宽的一栏里 Cue 那一格最多多大，圈的两头才不出栏
    static func widest(in width: CGFloat) -> CGFloat { (width - 2 * reach) / (2 * Track.reach.width) }

    struct Spot {
        let point: CGPoint
        /// 1 最近，-1 最远
        let near: Double
        let scale: Double
        let opacity: Double

        func hidden(in size: CGSize) -> Bool { near < 0 && abs(point.x - size.width / 2) < size.width * Track.body }
    }

    /// 斜着的一圈，按 Cue 那一格的大小算：圈心在它脚边，前面那段从脚下过，不挡脸
    enum Track {
        static let lap = 40.0
        static let level = 0.74
        static let reach = CGSize(width: 0.8, height: 0.26)
        static let tilt = -0.16
        /// Cue 的半个身子占那一格几成宽
        static let body = 0.3
        /// 来去时在圈外多远
        private static let far = 0.45

        static func spot(_ moon: Moon, _ clock: Clock, at time: Double, in size: CGSize) -> Spot {
            spot(turn: clock.turned(at: time) / lap + moon.place.at(time), here: moon.here.at(time), raised: moon.raised.at(time), in: size)
        }

        static func spot(turn: Double, here: Double = 1, raised: Double = 0, in size: CGSize) -> Spot {
            let angle = turn * 2 * .pi, out = 1 + far * (1 - here)
            let x = cos(angle) * reach.width * size.width * out, y = sin(angle) * reach.height * size.width * out
            return Spot(
                point: CGPoint(x: size.width / 2 + x * cos(tilt) - y * sin(tilt), y: size.height * level + x * sin(tilt) + y * cos(tilt)),
                near: sin(angle), scale: (0.91 + 0.17 * sin(angle)) * (1 + 0.25 * raised), opacity: min(max(here, 0), 1))
        }
    }
}
