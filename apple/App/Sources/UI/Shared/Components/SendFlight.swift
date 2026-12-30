import SwiftUI

/// 发出的那句从输入框飞进对话。按下时字留在输入框里原处（写进库、排出气泡要几帧，输入框这时已经空了，不留这一下空白）；
/// 气泡一排好就飞过去：竖着比横着快，走一道弧，一路显影出气泡的底（`DevelopingBubble`），落下时换成真的那颗（飞着时它透明）。
/// 一个对话区（`FloatingReply`）一份：输入框报字的位置（`origin`），气泡按这句在库里的编号（按下时定好）认出自己（`carries`）、报落点（`aim`）。
/// 只飞纯文字：带附件、批注、技能调用的气泡长相不同；没有看得见的落点就原地淡掉。减弱动态效果时不给这一份，不飞。
/// 只平移，不缩放：缩放时每帧重画字形。
@MainActor @Observable final class SendFlight {
    struct Trip: Equatable {
        let id: UUID
        let text: String
        let from: CGRect
    }

    struct Landing: Hashable {
        let frame: CGRect
        let look: BubbleLook
        let opacity: CGFloat

        /// 气泡里字的那一块
        var words: CGRect {
            let inset = look.padding
            return CGRect(x: frame.minX + inset.leading, y: frame.minY + inset.top, width: frame.width - inset.leading - inset.trailing, height: frame.height - inset.top - inset.bottom)
        }
    }

    private(set) var trip: Trip?
    private(set) var landing: Landing?
    @ObservationIgnored var origin: CGRect?

    func depart(_ draft: ComposerDraft, as id: UUID) {
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let origin, !text.isEmpty, draft.files.isEmpty, draft.importing.isEmpty, draft.attachments.isEmpty, draft.notes.isEmpty else { return }
        landing = nil
        trip = Trip(id: id, text: text, from: origin)
    }

    func carries(_ id: UUID) -> Bool { trip?.id == id }

    /// 落点压在输入框后面（对话没滚到最新）就不认：往下钻进输入框后面读不出去了哪。比的是输入框此刻的位置：键盘收起时它与对话一起往下挪。
    /// 认过之后又被压住（飞着时往回滚了）就不飞了，当场换成真的那颗。
    func aim(_ landing: Landing) {
        guard let trip, self.landing != landing else { return }
        guard landing.frame.maxY <= (origin ?? trip.from).minY else {
            if self.landing != nil { land(trip) }
            return
        }
        self.landing = landing
    }

    func land(_ trip: Trip) {
        guard self.trip == trip else { return }
        self.trip = nil
        landing = nil
    }

}

extension EnvironmentValues {
    @Entry var sendFlight: SendFlight?
}

extension View {
    /// 输入框的字区：报给这一页的飞行，发出时从这里起飞。
    func sendsFlight() -> some View { modifier(FlightOrigin()) }

    /// 正被飞着的那颗气泡：透明着，报落点。
    func flightLanding(_ flight: SendFlight?, look: BubbleLook, opacity: CGFloat) -> some View {
        modifier(FlightLanding(flight: flight, look: look, opacity: opacity))
    }
}

private struct FlightOrigin: ViewModifier {
    @Environment(\.sendFlight) private var flight

    func body(content: Content) -> some View {
        if let flight {
            content.onGeometryChange(for: CGRect.self) { $0.frame(in: .named(floatingReplyPage)) } action: { flight.origin = $0 }
        } else {
            content
        }
    }
}

private struct FlightLanding: ViewModifier {
    let flight: SendFlight?
    let look: BubbleLook
    let opacity: CGFloat

    func body(content: Content) -> some View {
        if let flight {
            content.opacity(0)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(floatingReplyPage)) } action: {
                    flight.aim(SendFlight.Landing(frame: $0, look: look, opacity: opacity))
                }
        } else {
            content
        }
    }
}

struct SendFlightLayer: View {
    let flight: SendFlight

    var body: some View {
        if let trip = flight.trip {
            GeometryReader { layer in
                FlyingWords(flight: flight, trip: trip, base: layer.frame(in: .named(floatingReplyPage)).origin).id(trip.id)
            }
            .allowsHitTesting(false)
            .readerHidden(true)
        }
    }
}

private struct FlyingWords: View {
    let flight: SendFlight
    let trip: SendFlight.Trip
    let base: CGPoint
    @State private var spot: CGPoint
    @State private var developed = false
    @State private var gone = false
    @State private var legs = Legs()
    @Environment(\.palette) private var palette

    init(flight: SendFlight, trip: SendFlight.Trip, base: CGPoint) {
        self.flight = flight
        self.trip = trip
        self.base = base
        _spot = State(initialValue: trip.from.origin)
    }

    var body: some View {
        let landing = flight.landing
        Paragraphs(verbatim: trip.text, lineSpacing: Typography.readingLineSpacing, lineLimit: UserBubble.foldedLines)
            .font(Typography.reading).foregroundStyle(palette.ink)
            .frame(width: landing?.words.width ?? trip.from.width, alignment: .leading)
            .background {
                if developed, let look = landing?.look {
                    DevelopingBubble(palette: palette) { arrive(\.develop) }
                        .overlay { if let edge = palette.bubbleEdge { look.shape.strokeBorder(edge) } }
                        .clipShape(look.shape)
                        .padding(EdgeInsets(top: -look.padding.top, leading: -look.padding.leading, bottom: -look.padding.bottom, trailing: -look.padding.trailing))
                        .transition(.identity)
                }
            }
            .opacity(gone ? 0 : developed ? landing?.opacity ?? 1 : 1)
            // 字与半路才长出来的底当一整块挪：不拢成一块的话各走各的，底落在字后面
            .geometryGroup()
            .offset(x: spot.x - base.x, y: spot.y - base.y)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // 落点是气泡排出来的那一次更新里报的，那一次重（整段对话多排一条、让出高度）：从那一刻起算的话，等它画上屏已经走掉一大截，
            // 看着是字停了一下再一跳到位。等那一帧画上屏再起飞，也等到了对的落点：对话排完才跟到新的底，头一次报的低了一截，
            // 下一帧才改对。照头一次的飞，字先冲过头再弹回来。对话一帧里常排几遍，落点跟着报几次：漏掉最后一次的话飞到旧的那处，一直等不到落下
            .task(latest: landing) {
                if landing != nil { await NextFrame.drawn() }
                guard !Task.isCancelled else { return }
                fly(to: landing)
            }
            .task {
                try? await Task.sleep(for: Motion.Send.wait)
                guard !Task.isCancelled, flight.landing == nil else { return }
                withAnimation(Motion.fade) { gone = true } completion: { flight.land(trip) }
            }
    }

    /// 两个方向与显影各记各的最后一段：落点只在一个方向上挪了时，另一个方向还在走，都停了才落下；显影没完就落下的话，真的那颗一下盖掉还带色的格子。
    private struct Legs {
        var y = 0, x = 0, develop = 0
        var moving: Set<WritableKeyPath<Self, Int>> = []
    }

    /// 按下当帧就先往上起飞一小段（气泡要几帧后才排出来，停在原处会压着输入框里冒出来的占位字）；
    /// 落点到了、或在飞的途中挪了（滚到最新、键盘收起）就改终点：正飞着的那段照走完，与新的一段相加，位置与快慢都接得上。
    private func fly(to landing: SendFlight.Landing?) {
        guard !gone else { return }
        guard let landing else {
            withAnimation(Motion.Send.lift) { spot.y -= Motion.Send.takeoff }
            return
        }
        if !developed {
            legs.moving.insert(\.develop)
            withAnimation(Motion.Send.develop) { developed = true }
        }
        let to = landing.words.origin
        move(\.y, Motion.Send.lift, from: spot.y, to: to.y) { spot.y = to.y }
        move(\.x, Motion.Send.drift, from: spot.x, to: to.x) { spot.x = to.x }
        if legs.moving.isEmpty { flight.land(trip) }
    }

    /// 终点没挪（同一处又报了一次，只差小数点后几位）就不开新的一段：值没变的动画当场回调完成，会在半路落地。
    private func move(_ axis: WritableKeyPath<Legs, Int>, _ animation: Animation, from: CGFloat, to: CGFloat, _ change: () -> Void) {
        guard abs(to - from) >= Self.still else { return }
        start(axis, animation, change)
    }

    private func start(_ axis: WritableKeyPath<Legs, Int>, _ animation: Animation, _ change: () -> Void) {
        legs[keyPath: axis] += 1
        legs.moving.insert(axis)
        let current = legs[keyPath: axis]
        withAnimation(animation, completionCriteria: .logicallyComplete, change) {
            if legs[keyPath: axis] == current { arrive(axis) }
        }
    }

    private func arrive(_ leg: WritableKeyPath<Legs, Int>) {
        legs.moving.remove(leg)
        // 落点刚挪、新的一段还在等那一帧（`task(latest:)`）：不在旧终点落下，等它飞完
        let retargeted = flight.landing.map { abs($0.words.minX - spot.x) >= Self.still || abs($0.words.minY - spot.y) >= Self.still } ?? false
        if legs.moving.isEmpty, !retargeted { flight.land(trip) }
    }

    private static let still: CGFloat = 0.5
}
