import SwiftUI

/// 发出的一句走的路：从输入框里那几个字到水滴，从水滴到对话里的气泡。一个对话区（`FloatingReply`）一份。
/// 路上的都画在对话外面那一层：新的一条到了，对话整段上滑（`ContentLift`），画在里面就被一起带着走。位置都按 `floatingReplyPage` 量。
@MainActor @Observable final class SendPath {
    /// 从水滴落进对话的一颗：对话里那一颗先不露，落到了换它出来。水滴挂稳了就先建好、藏着（`awaits`）：
    /// 读到的那一刻对话正排进新的一条，那时才建的话主线程一口气忙过一帧，落下先停一下
    struct Landing: Identifiable {
        let id: UUID
        var face: UserBubbleFace
        var folds: ChatFolds?
        var from: CGRect?
        /// 还没读到的没有
        var to: CGRect?
    }

    /// 字正离开输入框：占位字等它走开再出来，不叠着
    private(set) var leaving: UUID?
    /// 摆成水滴、或正从水滴落下去的各在哪。位置挪了不惊动谁，只有多一颗、少一颗才更新界面
    private var spots: [UUID: Spot] = [:]
    private(set) var landings: [Landing] = []
    /// 输入框的字从哪起、是气泡里的字的几倍
    @ObservationIgnored var origin: (place: CGPoint, scale: CGFloat)?

    private final class Spot {
        var seat: CGRect
        init(_ seat: CGRect) { self.seat = seat }
    }

    /// 对话里这一颗还在水滴里、或正落下来
    func holds(_ id: UUID) -> Bool { spots[id] != nil }
    /// 此刻是不是，不订阅：排进对话那一下问一次，整段对话不用跟着每颗水滴的来去重算
    func held(_ id: UUID) -> Bool { _spots[id] != nil }

    func depart(_ id: UUID) {
        if origin != nil, !Motion.reduced { leaving = id }
    }

    func left(_ id: UUID) { if leaving == id { leaving = nil } }

    /// 水滴摆在哪
    func hangs(_ id: UUID, at seat: CGRect) {
        if let spot = _spots[id] { spot.seat = seat } else { spots[id] = Spot(seat) }
    }

    /// 水滴没了。没落进对话的（撤回了，或读到时他翻在别处）不再等它
    func gone(_ id: UUID) {
        left(id)
        if !landings.contains(where: { $0.id == id && $0.to != nil }) { release(id) }
    }

    /// 水滴挂稳了，等着读
    func awaits(_ id: UUID, face: UserBubbleFace) {
        guard !Motion.reduced, !landings.contains(where: { $0.id == id }) else { return }
        landings.append(Landing(id: id, face: face, folds: ChatFolds(), from: _spots[id]?.seat))
    }

    /// 对话里那一颗排在了 `seat`
    func lands(_ id: UUID, at seat: CGRect, face: UserBubbleFace, folds: ChatFolds?) {
        let index = landings.firstIndex { $0.id == id }
        if let index, landings[index].to != nil { return landings[index].to = seat }
        guard let from = _spots[id]?.seat, !Motion.reduced, seat.minY < from.maxY else { return release(id) }
        let landing = Landing(id: id, face: face, folds: folds, from: from, to: seat)
        if let index { landings[index] = landing } else { landings.append(landing) }
    }

    func release(_ id: UUID) {
        spots[id] = nil
        landings.removeAll { $0.id == id }
    }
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
            ForEach(path.landings) { landing in
                let size = (landing.to ?? landing.from)?.size, from = landing.from ?? .zero
                landing.face
                    .environment(\.chatFolds, landing.folds)
                    .frame(width: size?.width, height: size?.height, alignment: .topTrailing)
                    .modifier(Falling(from: CGPoint(x: from.maxX - (size?.width ?? 0), y: from.minY), to: landing.to?.origin) { path.release(landing.id) })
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
    @Environment(\.chatFolds) private var folds

    func body(content: Content) -> some View {
        let waits = path?.holds(id) == true && !Motion.reduced
        content.opacity(waits ? 0 : 1)
            .onGeometryChange(for: CGRect?.self) { waits ? $0.frame(in: .named(floatingReplyPage)) : nil } action: { seat in
                if let seat { path?.lands(id, at: seat, face: face, folds: folds) }
            }
    }
}

/// 从水滴那里走到对话里它该在的地方（左上角）；半路那地方挪了，从此刻的位置与快慢接着走。还没有地方去的藏着。
private struct Falling: ViewModifier {
    let from: CGPoint, goal: CGPoint?, done: () -> Void
    @State private var place: CGPoint?
    /// 还在走的几趟：改了道的那趟也会报走完，全报了才是到了
    @State private var legs = 0

    init(from: CGPoint, to goal: CGPoint?, done: @escaping () -> Void) { (self.from, self.goal, self.done) = (from, goal, done) }

    func body(content: Content) -> some View {
        let place = place ?? from
        content.offset(x: place.x, y: place.y)
            .opacity(self.place == nil ? 0 : 1).animation(Motion.yield, value: self.place == nil)
            // 不用 `onChange(initial:)`：它在头一帧画出来之前就跑，起点还没画过，一出来就在终点
            .onAppear { go(to: goal) }
            .onChange(of: goal) { go(to: $1) }
    }

    private func go(to goal: CGPoint?) {
        guard let goal else { return }
        legs += 1
        withAnimation(Motion.Send.land) { place = goal } completion: {
            legs -= 1
            if legs == 0 { done() }
        }
    }
}
