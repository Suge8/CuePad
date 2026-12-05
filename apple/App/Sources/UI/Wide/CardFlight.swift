import SwiftUI

/// 宽屏点开一条灵感：墙上那张卡长成盖在页上的编辑器（`CardCover`）；关上时卡还在屏上就缩回那张卡。
/// 只有点墙上那张卡打开时才长出来（`launch`）；从别处打开（搜索结果、Cue 里的链接）、卡不在屏上（滚走了）或减弱动态效果时不飞，
/// 盖层照旧原地淡入淡出：墙上恰好露着那张卡也不从它飞，动的起点不在人点的地方。
/// 飞的是纸的外形（`Flight`）：一张纸从卡上淡出来，框从卡长成盖层、便签色换成桌面色、细边与圆角收掉；飞到了编辑器在盖层里原样出现、纸淡掉。
/// 关上倒过来：盖层淡出的同时纸从盖层那么大淡出来、缩回卡上，落定后淡掉、卡露出来。卡一直在原处，被纸盖着，不先消失再出现。
/// 不飞快照：Mac 上 SwiftUI 画的内容截不下来（`cacheDisplay` 与图层自绘都是空白，实测），编辑器更截不了；两端同一种。
/// 飞到一半改主意（关上、再点开、点另一张）从屏上此刻的样子接着飞。
final class CardFlight {
    private var sources: [UUID: Source] = [:]
    fileprivate weak var cover: CoverMark.Mark?
    private var trips: [UUID: Trip] = [:]
    private var sequence = 0
    private var launched: (card: UUID, at: ContinuousClock.Instant)?

    fileprivate struct Source {
        weak var mark: FlightAnchor?
        let paper: CGColor
        let edge: CGColor
    }

    private struct Trip {
        let flight: Flight
        let id: Int
        let home: Bool
        let ends: ContinuousClock.Instant
    }

    fileprivate func register(_ card: UUID, _ source: Source) { sources[card] = source }

    fileprivate func unregister(_ card: UUID, mark: FlightAnchor) {
        if sources[card]?.mark === mark { sources[card] = nil }
    }

    /// 人点了墙上这张卡（卡自己的点按动作里报）：接着打开的盖层从它长出来。盖层挂上要等一两帧，过了 `launchWindow` 还没打开的不算
    /// （这张已在旁边并排开着，点了只是不动）。
    func launch(_ card: UUID) { launched = (card, .now) }

    private static let launchWindow = Duration.seconds(1)

    /// 飞向盖层；不飞（`flies` 为假：减弱动态效果）、不是点墙上的卡打开的、卡不在屏上时 false，盖层照旧淡入。
    func depart(_ card: UUID, flies: Bool) -> Bool {
        let tapped = launched.map { $0.card == card && $0.at.duration(to: .now) < Self.launchWindow } ?? false
        launched = nil
        // 盖层一次只盖一张：换下的那张正飞来的话飞回去
        for (other, trip) in trips where other != card && !trip.home { _ = home(other, flies: flies) }
        guard flies, let (root, cover, to) = coverFrame() else { return false }
        let target = FlightFrame(rect: to, paper: cover.paper)
        if let trip = trips[card] {
            go(card, trip.flight, home: false, to: target)
            return true
        }
        guard tapped, let (source, from) = sourceFrame(card, in: root) else { return false }
        go(card, Flight(at: Self.card(from, source), in: root), home: false, to: target)
        return true
    }

    /// 等飞到盖层；中途改成飞回去、盖层撤了时 false。
    func arrived(_ card: UUID) async -> Bool {
        while let trip = trips[card], !trip.home {
            let left = ContinuousClock.now.duration(to: trip.ends)
            guard left > .zero else { return true }
            guard (try? await Task.sleep(for: left)) != nil else { return false }
        }
        return false
    }

    /// 编辑器已在盖层里原样出现：纸淡掉。还在飞回别的卡的纸当场撤掉：它们的卡这时已在盖层底下，纸也正被这张后起飞、不透明的纸压着，不画到编辑器上面。
    func land(_ card: UUID) {
        guard let trip = trips[card], !trip.home else { return }
        trips[card] = nil
        trip.flight.dissolve()
        for (other, homing) in trips where homing.home {
            trips[other] = nil
            homing.flight.remove()
        }
    }

    /// 关上：卡还在屏上就缩回去，返回落定、纸淡掉的那一刻；不飞时 nil，正飞着的纸原地淡掉。
    func home(_ card: UUID, flies: Bool) -> Task<Void, Never>? {
        guard flies, let (root, cover, from) = coverFrame(), let (source, to) = sourceFrame(card, in: root) else {
            trips.removeValue(forKey: card)?.flight.dissolve()
            return nil
        }
        let flight = trips[card]?.flight ?? Flight(at: FlightFrame(rect: from, paper: cover.paper), in: root)
        let id = go(card, flight, home: true, to: Self.card(to, source))
        return Task {
            while let trip = trips[card], trip.id == id {
                let left = ContinuousClock.now.duration(to: trip.ends)
                guard left > .zero, (try? await Task.sleep(for: left)) != nil else { break }
            }
            guard trips[card]?.id == id else { return }
            trips[card] = nil
            flight.dissolve()
        }
    }

    @discardableResult private func go(_ card: UUID, _ flight: Flight, home: Bool, to frame: FlightFrame) -> Int {
        sequence += 1
        flight.move(to: frame, appearing: Motion.Fade.duration)
        trips[card] = Trip(flight: flight, id: sequence, home: home, ends: .now + .seconds(Motion.Glide.duration))
        return sequence
    }

    private func coverFrame() -> (CALayer, CoverMark.Mark, CGRect)? {
        guard let cover, let window = cover.window, let root = FlightAnchor.rootLayer(of: window), let rect = cover.frame(in: root) else { return nil }
        return (root, cover, rect)
    }

    private func sourceFrame(_ card: UUID, in root: CALayer) -> (Source, CGRect)? {
        guard let source = sources[card], let rect = source.mark?.frame(in: root) else { return nil }
        return (source, rect)
    }

    private static func card(_ rect: CGRect, _ source: Source) -> FlightFrame {
        FlightFrame(rect: rect, paper: source.paper, edge: source.edge, radius: Radius.card)
    }
}

extension View {
    /// 墙上的一张卡：点开时编辑器从这里长出来。
    func cardFlightSource(_ card: UUID) -> some View { modifier(CardFlightSpot(card: card)) }

    /// 盖着的编辑器长到这里。挂在一直在的那一层上，不随每次打开新建：Mac 上每加一个平台视图，AppKit 都重算整窗的指针区域。
    func cardFlightCover() -> some View { modifier(CardFlightCover()) }
}

/// 只在宽屏挂：窄屏点开是系统的放大转场（`zoomSource`）。
private struct CardFlightSpot: ViewModifier {
    let card: UUID
    @Environment(Workspace.self) private var workspace

    func body(content: Content) -> some View {
        if workspace.layout == .wide {
            content.background(SourceMark(flight: workspace.cardFlight, card: card))
        } else {
            content
        }
    }
}

private struct CardFlightCover: ViewModifier {
    @Environment(Workspace.self) private var workspace

    func body(content: Content) -> some View { content.background(CoverMark(flight: workspace.cardFlight)) }
}

private struct SourceMark {
    let flight: CardFlight
    let card: UUID

    final class Mark: FlightAnchor {
        weak var flight: CardFlight?
        var card: UUID?
    }

    func update(_ mark: Mark, _ environment: EnvironmentValues) {
        if let old = mark.card, old != card { flight.unregister(old, mark: mark) }
        mark.card = card
        mark.flight = flight
        let palette = environment.palette
        flight.register(card, .init(mark: mark, paper: palette.note.resolve(in: environment).cgColor, edge: palette.hair.resolve(in: environment).cgColor))
    }

    static func dismantle(_ mark: Mark) {
        if let card = mark.card { mark.flight?.unregister(card, mark: mark) }
    }
}

/// 页那一块换到别处时，新的先进窗口、旧的后撤：进窗口时登记，撤的时候只清自己。
private struct CoverMark {
    let flight: CardFlight

    final class Mark: FlightAnchor {
        weak var flight: CardFlight?
        var paper: CGColor?

        #if os(iOS)
        override func didMoveToWindow() {
            super.didMoveToWindow()
            joined(window != nil)
        }
        #else
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            joined(window != nil)
        }
        #endif

        private func joined(_ joined: Bool) {
            if joined { flight?.cover = self } else if flight?.cover === self { flight?.cover = nil }
        }
    }

    func make() -> Mark {
        let mark = Mark()
        mark.flight = flight
        return mark
    }

    func update(_ mark: Mark, _ environment: EnvironmentValues) {
        mark.paper = environment.palette.desk.resolve(in: environment).cgColor
    }
}

#if os(iOS)
extension SourceMark: UIViewRepresentable {
    func makeUIView(context: Context) -> Mark { Mark() }
    func updateUIView(_ mark: Mark, context: Context) { update(mark, context.environment) }
    static func dismantleUIView(_ mark: Mark, coordinator: ()) { dismantle(mark) }
}

extension CoverMark: UIViewRepresentable {
    func makeUIView(context: Context) -> Mark { make() }
    func updateUIView(_ mark: Mark, context: Context) { update(mark, context.environment) }
}
#else
extension SourceMark: NSViewRepresentable {
    func makeNSView(context: Context) -> Mark { Mark() }
    func updateNSView(_ mark: Mark, context: Context) { update(mark, context.environment) }
    static func dismantleNSView(_ mark: Mark, coordinator: ()) { dismantle(mark) }
}

extension CoverMark: NSViewRepresentable {
    func makeNSView(context: Context) -> Mark { make() }
    func updateNSView(_ mark: Mark, context: Context) { update(mark, context.environment) }
}
#endif

