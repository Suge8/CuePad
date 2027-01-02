import SwiftUI

nonisolated extension Transaction {
    /// 这一次换位由渲染端挪（`LineupSlide`）；值是本来的动画，照旧由 SwiftUI 走的那几处拿回来用（`unslid`）
    @Entry nonisolated var slides: Animation?
}

extension View {
    /// 换位由渲染端挪的一整片：当场排到新位置。里面一起走的每一格挂 `slid`，各自的来去挂 `unslid`（转场）；
    /// 都没挂的那一处当场到终点，不淡不挪。
    func slidLane() -> some View { transaction { if $0.slides != nil { $0.animation = nil } } }

    /// 一起走的一格（一张卡、一行、一个标题）：它在哪由渲染端挪，它里面变了的（换字、记号的来去、长高）照旧由 SwiftUI 走
    func slid() -> some View {
        #if os(macOS)
        transaction { if let animation = $0.slides { $0.animation = animation } }.geometryGroup().slidLane()
        #else
        self
        #endif
    }

    /// 换位由渲染端挪的一片：挂在滚动区的内容上。`fades`：新来的层由渲染端淡入。
    func lineupStage(fades: Bool = false) -> some View {
        #if os(macOS)
        background { LineupStage(fades: fades) }
        #else
        self
        #endif
    }
}

extension Transition {
    /// 换位交给渲染端时，这一处的来去照旧由 SwiftUI 走
    func unslid() -> some Transition { LineupUnslid(base: self) }
}

extension AnyTransition {
    /// 会话条里的行、看板上做完的一格的来去：淡入淡出。来的那一下换位交给渲染端时，淡入也由它画（`lineupStage(fades:)`）
    static var slidIn: AnyTransition { AnyTransition(SlidIn()) }
}

nonisolated private struct LineupUnslid<Base: Transition>: Transition {
    let base: Base

    nonisolated func body(content: Content, phase: TransitionPhase) -> some View { content.transaction { if let animation = $0.slides { $0.animation = animation } } body: { base.apply(content: $0, phase: phase) } }
}

nonisolated private struct SlidIn: Transition {
    nonisolated func body(content: Content, phase: TransitionPhase) -> some View {
        content.transaction {
            if let animation = $0.slides { $0.animation = phase == .didDisappear ? animation : nil }
        } body: {
            $0.opacity(phase.isIdentity ? 1 : 0)
        }
    }
}

#if os(macOS)
import AppKit
import CueStore
import QuartzCore

private struct LineupStage: NSViewRepresentable {
    let fades: Bool
    @Environment(\.boardLane) private var lane
    @Environment(Workspace.self) private var workspace

    func makeNSView(context: Context) -> LineupSlide.Stage {
        let stage = LineupSlide.Stage(fades: fades, lane: lane)
        workspace.lineup.stages.add(stage)
        return stage
    }

    func updateNSView(_ stage: LineupSlide.Stage, context: Context) {}
}

/// 会话条与看板换位（`Lineup.show`）：排版只排一次、当场到终点，每一层在渲染端叠一段从旧处回到新处的弹簧，主线程不逐帧参与。
/// 弹簧是线性的，叠加的几段合起来就是 SwiftUI 半路改道时那条接着走的曲线：走到一半又变，旧的那段不动，只再叠一段。
/// 新来的层没有旧处，当场在终点。
struct LineupSlide {
    final class Stage: NSView {
        let fades: Bool
        /// 看板的哪一列；nil 是会话条
        let lane: TaskBoard.Column?

        init(fades: Bool, lane: TaskBoard.Column?) {
            (self.fades, self.lane) = (fades, lane)
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// 滚动区露着的那一片：内容变矮时它自己也会跟着滚
        fileprivate var root: CALayer? { isHiddenOrHasHiddenAncestor ? nil : enclosingScrollView?.contentView.layer }
    }

    /// 一层在滚动区里的框；拿着它，免得撤掉后地址被新的层用上
    private struct Spot {
        let layer: CALayer
        let parent: CALayer
        let order: Int
        let frame: CGRect
    }

    /// 一层的坐标在滚动区里从哪起、竖着朝哪边
    private struct Space {
        var origin = CGPoint.zero
        var down: CGFloat = 1

        func frame(_ layer: CALayer, of parent: CALayer) -> CGRect {
            let frame = layer.frame
            return CGRect(
                x: origin.x + frame.minX - parent.bounds.minX, y: origin.y + down * ((down > 0 ? frame.minY : frame.maxY) - parent.bounds.minY),
                width: frame.width, height: frame.height)
        }

        func inside(_ layer: CALayer, of parent: CALayer) -> Space {
            let frame = layer.frame, flipped = layer.isGeometryFlipped
            return Space(
                origin: CGPoint(x: origin.x + frame.minX - parent.bounds.minX, y: origin.y + down * ((flipped ? frame.maxY : frame.minY) - parent.bounds.minY)),
                down: flipped ? -down : down)
        }
    }

    /// 还在滑的一层：排版上已在终点（`frame`，滚动区里的框），看着还差多远
    private struct Gliding {
        let lane: TaskBoard.Column?
        let frame: CGRect
        let lag: CGVector
    }

    private static let key = "lineup"

    private let began = CACurrentMediaTime()
    private let stages: [(stage: Stage, root: CALayer)]
    private var gliding: [Gliding] = []
    private var spots: [ObjectIdentifier: Spot] = [:]
    /// 会话条的内容此刻从滚动区的哪里排起
    private var rail = CGPoint.zero

    init?(_ stages: NSHashTable<Stage>) {
        self.stages = stages.allObjects.compactMap { stage in stage.root.map { (stage, $0) } }
        guard !self.stages.isEmpty, !Motion.reduced else { return nil }
        for (stage, root) in self.stages {
            visit(root, in: Space(), lag: .zero, lane: stage.lane)
            guard stage.lane == nil, let layer = stage.layer, let spot = spots[ObjectIdentifier(layer)] else { continue }
            rail = spot.frame.origin
        }
    }

    private mutating func visit(_ parent: CALayer, in space: Space, lag: CGVector, lane: TaskBoard.Column?) {
        for layer in parent.sublayers ?? [] where Self.shown(layer) {
            let frame = space.frame(layer, of: parent)
            var lag = lag
            if layer.animationKeys()?.contains(where: { $0.hasPrefix(Self.key) }) == true, let seen = layer.presentation() {
                lag.dx += seen.position.x - layer.position.x
                lag.dy += (seen.position.y - layer.position.y) * space.down
            }
            if hypot(lag.dx, lag.dy) >= 0.5 {
                gliding.append(Gliding(lane: lane, frame: frame, lag: lag))
            }
            spots[ObjectIdentifier(layer)] = Spot(layer: layer, parent: parent, order: spots.count, frame: frame)
            visit(layer, in: space.inside(layer, of: parent), lag: lag, lane: lane)
        }
    }

    /// `Lineup.seen`
    func seen(_ frame: CGRect, in lane: TaskBoard.Column?) -> CGRect {
        let placed = frame, frame = lane == nil ? frame.offsetBy(dx: rail.x, dy: rail.y) : frame
        let here = gliding.first { $0.lane == lane && abs($0.frame.midX - frame.midX) < 1 && abs($0.frame.midY - frame.midY) < 1 && abs($0.frame.height - frame.height) < 1 }
        return here.map { placed.offsetBy(dx: $0.lag.dx, dy: $0.lag.dy) } ?? placed
    }

    /// 刚来的 `NSView`，里面还没画：怎么出现由它自己管（会话条里走着的那张卡，`RailTripStage`）
    private static func hollow(_ layer: CALayer) -> Bool { layer.delegate is NSView && (layer.sublayers ?? []).allSatisfy(hollow) }

    private static func shown(_ layer: CALayer) -> Bool { !layer.isHidden && layer.opacity > 0 }

    func play() {
        for window in Set(stages.compactMap(\.stage.window)) { window.contentView?.layoutSubtreeIfNeeded() }
        let gone = Dictionary(grouping: spots.values.filter { $0.layer.superlayer == nil }.sorted { $0.order < $1.order }) { ObjectIdentifier($0.parent) }
        for (stage, root) in stages { play(root, in: Space(), carried: .zero, fades: stage.fades, floor: root.bounds.height, gone: gone) }
    }

    private func play(_ parent: CALayer, in space: Space, carried: CGVector, fades: Bool, floor: CGFloat, gone: [ObjectIdentifier: [Spot]]) {
        // 懒加载的一列只排露着的几张：从下沿外面上来的没有旧处，被挤到下沿外面的当场撤掉。两种都跟着最底下那张还在的走
        var tail: (now: CGRect, by: CGVector)?
        for layer in parent.sublayers ?? [] where Self.shown(layer) {
            guard let was = spots[ObjectIdentifier(layer)]?.frame else { continue }
            let now = space.frame(layer, of: parent)
            if tail.map({ now.minY >= $0.now.minY }) ?? true { tail = (now, CGVector(dx: 0, dy: was.minY - now.minY)) }
        }
        for layer in parent.sublayers ?? [] where Self.shown(layer) {
            var wanted = carried, fades = fades
            let inner = space.inside(layer, of: parent), now = space.frame(layer, of: parent)
            if let was = spots[ObjectIdentifier(layer)]?.frame {
                // 比左上角，不比中心：装着一整片的那层变高了不算挪，里面新来的才不跟着它走
                wanted = CGVector(dx: was.minX - now.minX, dy: was.minY - now.minY)
                // 裁着里面的那一块（项目底下的几行）跟着长、跟着收：一步收完的话，还没滑上来的几行先被裁掉
                let taller = layer.masksToBounds && layer.contents == nil && inner.down > 0 ? was.height - now.height : 0
                slide(layer, by: CGVector(dx: wanted.dx - carried.dx, dy: (wanted.dy - carried.dy + taller * layer.anchorPoint.y) * space.down))
                slide(layer, "bounds.size.height", by: taller)
            } else if let tail, tail.by.dy > 0, now.minY >= tail.now.minY, now.minY + tail.by.dy >= floor {
                wanted = tail.by
                slide(layer, by: CGVector(dx: wanted.dx - carried.dx, dy: (wanted.dy - carried.dy) * space.down))
                fades = false
            } else if fades, !Self.hollow(layer) {
                slide(layer, "opacity", by: -CGFloat(layer.opacity))
                fades = false
            }
            play(layer, in: inner, carried: wanted, fades: fades, floor: floor, gone: gone)
        }
        guard let tail, tail.by.dy < 0 else { return }
        for spot in gone[ObjectIdentifier(parent)] ?? [] where spot.frame.minY < floor && spot.frame.minY - tail.by.dy >= floor {
            leave(spot, by: tail.by, in: space, carried: carried, gone: gone)
        }
    }

    /// 被挤到下沿外面的那一张，SwiftUI 已经撤掉、把它的层一层层拆开了：照原样装回去，留到滑出去为止
    private func leave(_ spot: Spot, by way: CGVector, in space: Space, carried: CGVector, gone: [ObjectIdentifier: [Spot]]) {
        func restore(_ layer: CALayer) {
            for part in gone[ObjectIdentifier(layer)] ?? [] {
                layer.addSublayer(part.layer)
                restore(part.layer)
            }
        }
        let layer = spot.layer, now = space.frame(layer, of: spot.parent)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { layer.removeFromSuperlayer() }
        layer.position.y += (spot.frame.minY - way.dy - now.minY) * space.down
        restore(layer)
        spot.parent.addSublayer(layer)
        slide(layer, by: CGVector(dx: way.dx - carried.dx, dy: (way.dy - carried.dy) * space.down))
        CATransaction.commit()
    }

    private func slide(_ layer: CALayer, by way: CGVector) {
        slide(layer, "position.x", by: way.dx)
        slide(layer, "position.y", by: way.dy)
    }

    private func slide(_ layer: CALayer, _ keyPath: String, by distance: CGFloat) {
        guard abs(distance) >= 0.1 else { return }
        let spring = CASpringAnimation(perceptualDuration: Motion.Spring.travel.duration, bounce: Motion.Spring.travel.bounce)
        (spring.keyPath, spring.fromValue, spring.toValue, spring.isAdditive, spring.duration) = (keyPath, distance, 0, true, spring.settlingDuration)
        layer.add(spring, forKey: "\(Self.key) \(keyPath) \(began)")
    }
}
#endif
