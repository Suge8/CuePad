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

    func left(_ cards: [SessionRailRows.WaitCard], lit: (UUID) -> Bool) {
        guard !Motion.reduced else { return }
        for card in cards where lit(card.id) { if let from = frame(.card(card.id)) { fly(Trip(card: card, from: from)) } }
    }

    func came(_ cards: [SessionRailRows.WaitCard]) {
        guard !Motion.reduced else { return }
        for card in cards {
            let project = card.items[0].session.projectID ?? Project.defaultID
            guard let from = frame(.row(card.id)).map(SessionRailCell.ground) ?? frame(.project(project)) else { continue }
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

private struct RailTripView: View {
    let trip: RailTrips.Trip
    let trips: RailTrips
    @State private var along: CGFloat = 0

    var body: some View {
        RailTripFrame(trip: trip, trips: trips, along: along)
            .onAppear { withAnimation(Motion.travel) { along = 1 } }
            .allowsHitTesting(false).readerHidden(true)
    }
}

/// 每一帧照落点此刻的框走：底下的几行这时也在让位。两份字与光都按起点、终点的大小排好，一路只平移、收口（`Closing`）：
/// 跟着变大小的话，里面那几层（`StateGlow`、`GrainTide`）每动一下就要整条重排，一帧里排好几遍。
private struct RailTripFrame: View, Animatable {
    let trip: RailTrips.Trip
    let trips: RailTrips
    var along: CGFloat

    var animatableData: CGFloat {
        get { along }
        set { along = newValue }
    }

    var body: some View {
        let rises = trip.rises, along = rises ? 1 - along : along, item = trip.card.items[0]
        // 走的总是卡这一头到行那一头：长成卡时倒着放。卡刚排出来的头一帧还没量到它的框
        let from = rises ? trips.frame(.card(trip.id)) ?? CGRect(origin: trip.from.origin, size: CGSize(width: trip.from.width, height: RowMetrics.height)) : trip.from
        let row = rises ? trip.from : trips.frame(.row(trip.id)).map(SessionRailCell.ground)
        let to = row ?? trips.frame(.project(trip.project)) ?? from.offsetBy(dx: 0, dy: from.height)
        let mix = { (a: CGFloat, b: CGFloat) in a + (b - a) * along }, part = { (from: CGFloat, to: CGFloat) in min(max((along - from) / (to - from), 0), 1) }
        // 两份的名字叠在同一处走：卡里它在第一行，行里它在正中
        let title = CGPoint(x: mix(RailWaitCard.titleSpot.x, SessionRailCell.titleSpot), y: mix(RailWaitCard.titleSpot.y, SessionRailCell.height / 2))
        let shape = Closing(size: CGSize(width: mix(from.width, to.width), height: mix(from.height, to.height)), radius: mix(Radius.card, Radius.row))
        ZStack(alignment: .topLeading) {
            // 盖得住越过的几行字，又透着底下的颜色：会话条在 Mac 上压着天，在手机上压着一层灰
            shape.fill(.regularMaterial).opacity(1 - part(0.8, 1))
            RailWaitCard.Face(items: trip.card.items, selected: false)
                .frame(width: from.width, height: from.height, alignment: .topLeading)
                .offset(x: title.x - RailWaitCard.titleSpot.x, y: title.y - RailWaitCard.titleSpot.y)
                .opacity(1 - part(0.15, 0.5))
            SessionRailCell.Face(item: item, selected: false, step: false, live: false, bare: true)
                .padding(.horizontal, RowMetrics.bleed)
                .frame(width: from.width, height: SessionRailCell.height, alignment: .leading)
                .offset(x: title.x - SessionRailCell.titleSpot, y: title.y - SessionRailCell.height / 2)
                .opacity(part(0.4, 0.75))
        }
        .changeLight(trip.id, radius: 0)
        .frame(width: from.width, height: from.height)
        .clipShape(shape)
        .opacity(row == nil ? 1 - part(0.7, 1) : 1)
        .offset(x: mix(from.minX, to.minX), y: mix(from.minY, to.minY))
    }
}

/// 从左上角收口的一块圆角：卡收成一行
nonisolated private struct Closing: Shape {
    let size: CGSize
    let radius: CGFloat

    func path(in rect: CGRect) -> Path { Path(roundedRect: CGRect(origin: rect.origin, size: size), cornerRadius: radius, style: .continuous) }
}
