import CueStore
import SwiftUI

/// 会话条里一张等你的卡离开时，收成一行、落到它的项目底下；一行停下来等你时，从那一行长成顶上的卡：看得出是同一件。
/// 走的是盖在整条内容上面的一份（卡的样子淡成行的样子），真的那一行在原处排好、先藏着，落定了露出来：直接挪那一行的话，它被展开那一组的遮罩裁掉，也压在后面几行底下。
/// 项目收着、那一行没排出来时落进项目那一行，淡掉。卡离开时只有这件事此刻有光（`ChangeStage.lights`）才走：被删、归档，几十件一起变时照旧淡掉。
@Observable final class RailTrips {
    nonisolated static let space = "railTrips"

    enum Place: Hashable { case card(UUID), row(UUID), project(UUID) }

    struct Trip: Identifiable {
        let card: SessionRailRows.WaitCard
        let from: CGRect
        /// 行长成卡；否则是卡收成行
        var rises = false
        /// 走之前它的项目那一行在哪：那一组此刻正从那里让到新的位置
        var was: CGRect?
        let began = CACurrentMediaTime()
        var id: UUID { card.id }
        var project: UUID { card.items[0].session.projectID ?? Project.defaultID }
    }

    final class Spot { var frame = CGRect.null }
    private struct Held { weak var spot: Spot? }

    private(set) var flying: [UUID: Trip] = [:]
    @ObservationIgnored private var landing: [UUID: Task<Void, Never>] = [:]
    /// 视图走了，它那一处自己就空了
    @ObservationIgnored private var held: [Place: Held] = [:]

    func hold(_ spot: Spot, at place: Place) { held[place] = Held(spot: spot) }

    func frame(_ place: Place) -> CGRect? { held[place]?.spot.flatMap { $0.frame.isNull ? nil : $0.frame } }

    func left(_ cards: [SessionRailRows.WaitCard], lit: (UUID) -> Bool, seen: (CGRect) -> CGRect) {
        guard !Motion.reduced else { return }
        for card in cards where lit(card.id) {
            guard let from = frame(.card(card.id)).map(seen) else { continue }
            fly(Trip(card: card, from: from, was: frame(.project(card.items[0].session.projectID ?? Project.defaultID))))
        }
    }

    func came(_ cards: [SessionRailRows.WaitCard], seen: (CGRect) -> CGRect) {
        guard !Motion.reduced else { return }
        for card in cards {
            let project = card.items[0].session.projectID ?? Project.defaultID
            guard let from = frame(.row(card.id)).map(seen).map(SessionRailCell.ground) ?? frame(.project(project)).map(seen) else { continue }
            fly(Trip(card: card, from: from, rises: true))
        }
    }

    /// 到时就落下，不等 `withAnimation` 的 completion：摆位一次接一次换时系统会漏报（macOS 27.3 实测），漏了真的那一处就一直藏着
    private func fly(_ trip: Trip) {
        landing[trip.id]?.cancel()
        flying[trip.id] = trip
        landing[trip.id] = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(Motion.Spring.travel.duration))) != nil else { return }
            self?.flying[trip.id] = nil
            self?.landing[trip.id] = nil
        }
    }
}

extension EnvironmentValues {
    @Entry var railTrips: RailTrips?
}

extension View {
    func railSpot(_ place: RailTrips.Place?) -> some View { modifier(RailSpot(place: place)) }

    /// 落下来的那一份还在路上时，真的那一行先藏着
    func railLands(_ work: UUID?) -> some View { modifier(RailLands(work: work)) }

    func railTrips(_ trips: RailTrips) -> some View {
        overlay(alignment: .topLeading) { ForEach(Array(trips.flying.values)) { RailTripView(trip: $0, trips: trips) } }
            .coordinateSpace(.named(RailTrips.space))
            .environment(\.railTrips, trips)
    }
}

private struct RailSpot: ViewModifier {
    let place: RailTrips.Place?
    @Environment(\.railTrips) private var trips
    @State private var spot = RailTrips.Spot()

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(RailTrips.space)) } action: { spot.frame = $0 }
            .onChange(of: place, initial: true) { if let place { trips?.hold(spot, at: place) } }
    }
}

private struct RailLands: ViewModifier {
    let work: UUID?
    @Environment(\.railTrips) private var trips

    func body(content: Content) -> some View {
        let away = work.map { trips?.flying[$0] != nil } ?? false
        content
            .background { Color.clear.changeLight(away ? nil : work, radius: Radius.row).padding(SessionRailCell.margins) }
            .opacity(away ? 0 : 1)
    }
}

/// 走的那一份从这张卡上起步：原来的卡当场让开，不留在原处淡
struct RailLeaves: ViewModifier {
    let work: UUID?
    @Environment(\.railTrips) private var trips

    func body(content: Content) -> some View { content.opacity(work.map { trips?.flying[$0] != nil } ?? false ? 0 : 1) }
}

/// 走到几成时的样子：0 是卡这一头，1 是行那一头，长成卡时倒着放
private struct RailTripPose {
    let frame: CGRect
    let radius: CGFloat
    /// 两份的名字叠在同一处走：卡里它在第一行，行里它在正中
    let title: CGPoint
    /// `whole`：落进项目那一行的，到了就淡掉
    let whole, material, card, line: CGFloat

    init(from: CGRect, to: CGRect, along: CGFloat, lands: Bool) {
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * along }
        func part(_ from: CGFloat, _ to: CGFloat) -> CGFloat { min(max((along - from) / (to - from), 0), 1) }
        frame = CGRect(x: mix(from.minX, to.minX), y: mix(from.minY, to.minY), width: mix(from.width, to.width), height: mix(from.height, to.height))
        radius = mix(Radius.card, Radius.row)
        title = CGPoint(x: mix(RailWaitCard.titleSpot.x, SessionRailCell.titleSpot), y: mix(RailWaitCard.titleSpot.y, SessionRailCell.height / 2))
        (whole, material, card, line) = (lands ? 1 : 1 - part(0.7, 1), 1 - part(0.8, 1), 1 - part(0.15, 0.5), part(0.4, 0.75))
    }
}

private extension RailTrips {
    /// 卡刚排出来的头一帧还没量到它的框
    func ends(of trip: Trip) -> (from: CGRect, to: CGRect, lands: Bool) {
        let from = trip.rises ? frame(.card(trip.id)) ?? CGRect(origin: trip.from.origin, size: CGSize(width: trip.from.width, height: RowMetrics.height)) : trip.from
        let row = trip.rises ? trip.from : frame(.row(trip.id)).map(SessionRailCell.ground)
        return (from, row ?? frame(.project(trip.project)) ?? from.offsetBy(dx: 0, dy: from.height), row != nil)
    }
}

/// 卡、行两份都按起点的大小排好，一路只平移、收口：跟着变大小的话，里面那几层（浪、`GrainTide`）每动一下就要整条重排，一帧里排好几遍
private struct RailTripView: View {
    let trip: RailTrips.Trip
    let trips: RailTrips

    #if os(macOS)
    var body: some View { RailTripStage(trip: trip, trips: trips).allowsHitTesting(false).readerHidden(true) }
    #else
    @State private var along: CGFloat = 0

    var body: some View {
        RailTripFrame(trip: trip, trips: trips, along: along)
            .onAppear { withAnimation(Motion.travel) { along = 1 } }
            .allowsHitTesting(false).readerHidden(true)
    }
    #endif

    /// 盖得住越过的几行字，又透着底下的颜色：会话条在 Mac 上压着天，在手机上压着一层灰
    static var material: some View { Rectangle().fill(.regularMaterial) }

    static func card(_ trip: RailTrips.Trip) -> some View { RailWaitCard.Face(items: trip.card.items, selected: false).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) }

    static func line(_ trip: RailTrips.Trip) -> some View {
        SessionRailCell.Face(item: trip.card.items[0], selected: false, step: false, live: false, bare: true).padding(.horizontal, RowMetrics.bleed)
    }
}

#if os(iOS)
/// 手机上会话条的让位由 SwiftUI 逐帧挪，这一份跟着同一帧走：每一帧照落点此刻的框
private struct RailTripFrame: View, Animatable {
    let trip: RailTrips.Trip
    let trips: RailTrips
    var along: CGFloat

    var animatableData: CGFloat {
        get { along }
        set { along = newValue }
    }

    var body: some View {
        let ends = trips.ends(of: trip), from = ends.from
        let pose = RailTripPose(from: from, to: ends.to, along: trip.rises ? 1 - along : along, lands: ends.lands)
        let shape = Closing(size: pose.frame.size, radius: pose.radius)
        ZStack(alignment: .topLeading) {
            RailTripView.material.opacity(pose.material)
            RailTripView.card(trip)
                .frame(width: from.width, height: from.height)
                .offset(x: pose.title.x - RailWaitCard.titleSpot.x, y: pose.title.y - RailWaitCard.titleSpot.y)
                .opacity(pose.card)
            RailTripView.line(trip)
                .frame(width: from.width, height: SessionRailCell.height, alignment: .leading)
                .offset(x: pose.title.x - SessionRailCell.titleSpot, y: pose.title.y - SessionRailCell.height / 2)
                .opacity(pose.line)
        }
        .changeLight(trip.id, radius: 0)
        .frame(width: from.width, height: from.height)
        .clipShape(shape)
        .opacity(pose.whole)
        .offset(x: pose.frame.minX, y: pose.frame.minY)
    }
}

/// 从左上角收口的一块圆角：卡收成一行
nonisolated private struct Closing: Shape {
    let size: CGSize
    let radius: CGFloat

    func path(in rect: CGRect) -> Path { Path(roundedRect: CGRect(origin: rect.origin, size: size), cornerRadius: radius, style: .continuous) }
}
#else
/// Mac 上会话条的让位在渲染端（`LineupSlide`），这一份也是：材质、卡、行、光各是一层，起步时烘好一路的位置、大小与浓淡，主线程不逐帧参与
private struct RailTripStage: NSViewRepresentable {
    let trip: RailTrips.Trip
    let trips: RailTrips

    func makeNSView(context: Context) -> Host { Host(self, in: context.environment) }
    func updateNSView(_ host: Host, context: Context) {}

    final class Host: LoopHost {
        private let stage: RailTripStage
        private let environment: EnvironmentValues
        private let box = LoopHost(in: nil)
        private var parts: (material: NSView, card: NSView, line: NSView, light: NSView)?

        init(_ stage: RailTripStage, in environment: EnvironmentValues) {
            (self.stage, self.environment) = (stage, environment)
            super.init(in: environment.pageActivity)
        }

        required init?(coder: NSCoder) { fatalError() }

        /// 卡、行刚排出来的那一下还没量到它们的框：先停在起点，排完这一遍再起步
        override func place() {
            guard parts == nil, window != nil else { return }
            let trip = stage.trip
            let parts = (
                material: hosted(RailTripView.material), card: hosted(RailTripView.card(trip)), line: hosted(RailTripView.line(trip)),
                light: hosted(Color.clear.changeLight(trip.id, radius: 0)))
            self.parts = parts
            box.root.masksToBounds = true
            box.root.cornerCurve = .continuous
            for part in [parts.material, parts.card, parts.line, parts.light] { box.addSubview(part) }
            addSubview(box)
            play(moves: false)
            Task { [weak self] in self?.play(moves: true) }
        }

        /// 自己一层的一块 SwiftUI：渲染端单独挪它、淡它。只留几百毫秒，环境整份照抄
        private func hosted(_ content: some View) -> NSView {
            let view = NSHostingView(rootView: content.environment(\.self, environment))
            view.safeAreaRegions = []
            view.sizingOptions = []
            view.wantsLayer = true
            return view
        }

        private func play(moves: Bool) {
            guard let parts else { return }
            let trip = stage.trip, trips = stage.trips, (from, to, lands) = trips.ends(of: trip), late = CACurrentMediaTime() - trip.began
            let gives = trip.rises ? 0 : trip.was.flatMap { was in trips.frame(.project(trip.project)).map { was.minY - $0.minY } } ?? 0
            box.frame = from
            for part in [parts.material, parts.card, parts.light] { part.frame = CGRect(origin: .zero, size: from.size) }
            parts.line.frame = CGRect(x: 0, y: 0, width: from.width, height: SessionRailCell.height)

            let duration = Motion.Spring.travel.duration, travel = { Motion.Spring.travel.value(target: 1.0, time: $0) }, steps = Int((duration * 120).rounded())
            let poses = (0...steps).map { step in
                let moment = duration * Double(step) / Double(steps), along = travel(moves ? moment : 0)
                // 落点的那一组这时也在让位：照它此刻走到哪算
                return RailTripPose(from: from, to: to.offsetBy(dx: 0, dy: gives * (1 - travel(moment + late))), along: trip.rises ? 1 - along : along, lands: lands)
            }
            func bake(_ view: NSView, _ keyPath: String, _ value: (RailTripPose) -> Any) {
                let animation = CAKeyframeAnimation(keyPath: keyPath)
                (animation.values, animation.duration, animation.fillMode, animation.isRemovedOnCompletion) = (poses.map(value), duration, .both, false)
                view.layer?.add(animation, forKey: keyPath)
            }
            let anchor = box.root.anchorPoint
            bake(box, "bounds.size") { $0.frame.size }
            bake(box, "position") { CGPoint(x: $0.frame.minX + anchor.x * $0.frame.width, y: $0.frame.minY + anchor.y * $0.frame.height) }
            bake(box, "cornerRadius") { $0.radius }
            bake(box, "opacity") { $0.whole }
            bake(parts.material, "opacity") { $0.material }
            bake(parts.card, "transform.translation") { CGSize(width: $0.title.x - RailWaitCard.titleSpot.x, height: $0.title.y - RailWaitCard.titleSpot.y) }
            bake(parts.card, "opacity") { $0.card }
            bake(parts.line, "transform.translation") { CGSize(width: $0.title.x - SessionRailCell.titleSpot, height: $0.title.y - SessionRailCell.height / 2) }
            bake(parts.line, "opacity") { $0.line }
        }
    }
}
#endif
