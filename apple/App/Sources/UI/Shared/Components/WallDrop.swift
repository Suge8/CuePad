import CueStore
import SwiftUI

/// 灵感拖到墙上：对着哪一格。整面墙是一个落点，不每格一个：Mac 上 SwiftUI 的每个落点是一层系统视图，收侧栏、改窗口宽时都要跟着搬。
@Observable final class WallAim {
    nonisolated static let space = "wall"

    fileprivate(set) var tile: UUID?
    /// 各格在墙上的框，只在拖着灵感时记。
    @ObservationIgnored fileprivate var frames: [UUID: CGRect] = [:]

    /// 格与格之间的缝归最近的那一格：路过时不一明一灭。
    fileprivate func hit(_ point: CGPoint) -> (tile: UUID, frame: CGRect)? {
        frames.lazy.map { (tile: $0.key, frame: $0.value, away: $0.value.distance(to: point)) }
            .filter { $0.away <= Spacing.item }.min { $0.away < $1.away }.map { ($0.tile, $0.frame) }
    }
}

private extension CGRect {
    func distance(to point: CGPoint) -> CGFloat {
        hypot(max(minX - point.x, 0, point.x - maxX), max(minY - point.y, 0, point.y - maxY))
    }
}

extension View {
    /// 拖到文件夹上放进去，拖到另一条灵感上两条成一个文件夹。
    func wallDrop(_ aim: WallAim, tiles: [UUID: WallTile]) -> some View { modifier(WallDrop(aim: aim, tiles: tiles)) }

    func wallSpot(_ tile: UUID, _ aim: WallAim) -> some View { background { SpotReading(tile: tile, aim: aim) } }

    /// 别的灵感拖到这条上：它当场装进一只口袋，松手两条就成一个文件夹。
    func pockets(_ idea: UUID, _ aim: WallAim) -> some View { modifier(Pocket(idea: idea, aim: aim)) }
}

private struct WallDrop: ViewModifier {
    let aim: WallAim
    let tiles: [UUID: WallTile]
    @Environment(Workspace.self) private var workspace
    @Environment(\.cardDrags) private var drags

    func body(content: Content) -> some View {
        let dragged = drags?.current?.idea
        content
            .coordinateSpace(.named(WallAim.space))
            .cardDrop(isEnabled: dragged != nil, accepts: { aim.hit($0) != nil }, hover: { point in
                // 在它自己身上也接、什么都不做：不接的话宽屏的主区一拖起就亮起"开在旁边"
                let over = point.flatMap(aim.hit)?.tile, next = over == dragged ? nil : over
                if aim.tile != next { withAnimation(Motion.nudge) { aim.tile = next } }
            }, perform: { dragged, point in
                guard let idea = dragged.idea, let (id, frame) = aim.hit(point), id != idea, let tile = tiles[id] else { return }
                if tile.card.isFolder { workspace.file(idea, in: id) } else { workspace.stack(idea, on: tile.card, at: frame.center) }
            })
            .onChange(of: dragged) { if dragged == nil { aim.frames = [:] } }
            .sensoryFeedback(.selection, trigger: aim.tile) { $1 != nil }
    }
}

private struct SpotReading: View {
    let tile: UUID
    let aim: WallAim
    @Environment(\.cardDrags) private var drags

    var body: some View {
        if drags?.current?.idea != nil {
            Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .named(WallAim.space)) } action: { aim.frames[tile] = $0 }
        }
    }
}

/// 装进口袋的那条缩小一点、歪一点：顶上不动，底边是歪的轴。
private struct Tuck: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        guard amount != 0 else { return ProjectionTransform() }
        let scale = 1 - 0.2 * amount, middle = size.width / 2
        return ProjectionTransform(CGAffineTransform(translationX: -middle, y: 0)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: 0, y: -size.height))
            .concatenating(CGAffineTransform(rotationAngle: -2.5 * .pi / 180 * amount))
            .concatenating(CGAffineTransform(translationX: middle, y: size.height)))
    }
}

private struct Pocket: ViewModifier {
    let idea: UUID
    let aim: WallAim
    @Environment(Workspace.self) private var workspace
    @ScaledMetric(relativeTo: .body) private var height = NoteTile.height

    func body(content: Content) -> some View {
        let pocketed = aim.tile == idea || workspace.stacking.forming?.target == idea
        content
            .modifier(Tuck(amount: pocketed ? 1 : 0).ignoredByLayout())
            .background(alignment: .bottom) {
                SpotReading(tile: idea, aim: aim)
                if pocketed { FolderBack().frame(height: height * FolderBack.share).transition(Motion.appear) }
            }
            .overlay(alignment: .bottom) {
                if pocketed {
                    FolderFlap(dip: FolderFlap.dip).frame(height: height * FolderFlap.share)
                        .transition(Motion.spatial(.offset(y: height * 0.3).combined(with: .opacity)))
                }
            }
    }
}
