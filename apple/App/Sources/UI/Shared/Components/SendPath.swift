import SwiftUI

/// 发出的一句走的路：从输入框里那几个字到水滴，从水滴到对话里的气泡。一个对话区（`FloatingReply`）一份。
/// 路上的都画在对话外面那一层：新的一条到了，对话整段上滑（`ContentLift`），画在里面就被一起带着走。位置都按 `floatingReplyPage` 量。
@MainActor @Observable final class SendPath {
    /// 一句从挂成水滴到落进对话。落下时画的那一颗（`LandingLayer`）水滴挂稳了就建好、藏着：
    /// 读到的那一刻对话正排进新的一条，那时才建的话主线程一口气忙过一帧，落下先停一下
    @MainActor @Observable final class Trip: Identifiable {
        let id: UUID
        fileprivate(set) var face: UserBubbleFace
        /// 水滴在哪。挪了不惊动谁
        @ObservationIgnored fileprivate(set) var from: CGRect
        /// 对话里那一颗在哪：它先不露，落到了换它出来。还没读到的没有
        fileprivate(set) var to: CGRect?
        let folds = ChatFolds()

        fileprivate init(_ id: UUID, face: UserBubbleFace, from: CGRect) { (self.id, self.face, self.from) = (id, face, from) }
    }

    /// 字正离开输入框：占位字等它走开再出来，不叠着
    private(set) var leaving: UUID?
    private(set) var trips: [Trip] = []
    /// 输入框的字从哪起、是气泡里的字的几倍
    @ObservationIgnored var origin: (place: CGPoint, scale: CGFloat)?

    /// 对话里这一颗还在水滴里、或正落下来
    func holds(_ id: UUID) -> Bool { trips.contains { $0.id == id } }
    /// 这几句里有没有正落下来的
    func falls(among read: Set<UUID>) -> Bool { trips.contains { read.contains($0.id) } }
    /// 此刻是不是，不订阅：排进对话那一下问一次，整段对话不用跟着每颗水滴的来去重算
    func held(_ id: UUID) -> Bool { trip(id) != nil }
    private func trip(_ id: UUID) -> Trip? { _trips.first { $0.id == id } }

    func depart(_ id: UUID) {
        if origin != nil, !Motion.reduced { leaving = id }
    }

    func left(_ id: UUID) { if leaving == id { leaving = nil } }

    /// 水滴摆在哪，读到了画成什么样
    func hangs(_ id: UUID, at seat: CGRect, face: UserBubbleFace) {
        guard let trip = trip(id) else { return trips.append(Trip(id, face: face, from: seat)) }
        if trip.to == nil { trip.from = seat }
    }

    /// 水滴没了。没落进对话的（撤回了，或读到时他翻在别处）不再等它
    func gone(_ id: UUID) {
        left(id)
        if trip(id)?.to == nil { release(id) }
    }

    /// 对话里那一颗排在了 `seat`
    func lands(_ id: UUID, at seat: CGRect, face: UserBubbleFace) {
        guard let trip = trip(id), !Motion.reduced, trip.to != nil || seat.minY < trip.from.maxY else { return release(id) }
        if trip.to == nil { trip.face = face }
        trip.to = seat
    }

    func release(_ id: UUID) { trips.removeAll { $0.id == id } }
}

extension EnvironmentValues {
    @Entry var sendPath: SendPath?
}

extension View {
    /// 输入框的字区：发出时从这里起飞。`scale`：字是气泡里的几倍
    func departsHere(scale: CGFloat = 1) -> some View { modifier(Departing(scale: scale)) }

    /// 对话里读到了的一颗：从水滴来的，等落到了才露
    func landsHere(_ id: UUID, face: UserBubbleFace) -> some View { modifier(LandingSpot(id: id, face: face)) }
}

/// 正落下去的几颗，与等着落下去、还藏着的
struct LandingLayer: View {
    let path: SendPath

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Motion.reduced ? [] : path.trips.filter { $0.to != nil || $0.id != path.leaving }) { trip in
                let size = trip.to?.size ?? trip.from.size
                trip.face
                    .environment(\.chatFolds, trip.folds)
                    .frame(width: size.width, height: size.height, alignment: .topTrailing)
                    .modifier(Falling(from: CGPoint(x: trip.from.maxX - size.width, y: trip.from.minY), to: trip.to?.origin) { path.release(trip.id) })
                    .transition(.identity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .readerHidden(true)
    }
}

private struct Departing: ViewModifier {
    let scale: CGFloat
    @Environment(\.sendPath) private var path

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGPoint.self) { $0.frame(in: .named(floatingReplyPage)).origin } action: { path?.origin = ($0, scale) }
    }
}

private struct LandingSpot: ViewModifier {
    let id: UUID
    let face: UserBubbleFace
    @Environment(\.sendPath) private var path

    func body(content: Content) -> some View {
        let waits = path?.holds(id) == true && !Motion.reduced
        content.opacity(waits ? 0 : 1)
            .onGeometryChange(for: CGRect?.self) { waits ? $0.frame(in: .named(floatingReplyPage)) : nil } action: { seat in
                if let seat { path?.lands(id, at: seat, face: face) }
            }
    }
}

/// 从水滴那里走到对话里它该在的地方（左上角）；半路那地方挪了，从此刻的位置与快慢接着走。还没有地方去的藏着。
private struct Falling: ViewModifier {
    let from: CGPoint, goal: CGPoint?, done: () -> Void
    @State private var place: CGPoint?

    init(from: CGPoint, to goal: CGPoint?, done: @escaping () -> Void) { (self.from, self.goal, self.done) = (from, goal, done) }

    func body(content: Content) -> some View {
        content.modifier(Way(at: place ?? from, goal: goal, arrived: done))
            .opacity(place == nil ? 0 : 1).animation(Motion.yield, value: place == nil)
            // 不用 `onChange(initial:)`：它在头一帧画出来之前就跑，起点还没画过，一出来就在终点
            .onAppear { go(to: goal) }
            .onChange(of: goal) { go(to: $1) }
    }

    private func go(to goal: CGPoint?) {
        if let goal { withAnimation(Motion.Send.land) { place = goal } }
    }

    /// 到没到看它这一帧走到了哪，不等动画报走完：弹簧停稳之后还要过一阵才报，接着来的（`LiveFigure`）就空一拍
    private struct Way: ViewModifier, Animatable {
        var at: CGPoint
        let goal: CGPoint?
        let arrived: () -> Void

        /// 差这么点看不出还在动
        private static let near: CGFloat = 1

        var animatableData: CGPoint.AnimatableData {
            get { at.animatableData }
            set { at.animatableData = newValue }
        }

        func body(content: Content) -> some View {
            content.offset(x: at.x, y: at.y)
                .onChange(of: goal.map { hypot($0.x - at.x, $0.y - at.y) < Self.near } ?? false, initial: true) { if $1 { arrived() } }
        }
    }
}
