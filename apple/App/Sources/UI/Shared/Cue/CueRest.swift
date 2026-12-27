import CueStore
import SwiftUI

/// 没有等你的事：Cue 乘着它那朵云飘在页头与回复框之间那一块的正中，回复框长高就跟着让，盖不住；在跑的那几件绕着它转（`CueOrbit`）。
/// 指着哪颗，整圈停下、那句话换成它的名字；点了就去那一件。
/// 人、云与圈由页底那层画（`CueSky`），这里只排位置、接指针（`CueStand`）：有事时、换到对话时它还是同一只，从这里落回去。
struct CueRest: View {
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @State private var orbit = CueOrbit()
    @ScaledMetric(relativeTo: .title2) private var line: CGFloat = 36

    var body: some View {
        GeometryReader { room in
            let side = max(0, min(CueSky.side, room.size.height - line - Self.gap, room.size.width * Self.share))
            VStack(spacing: Self.gap) {
                Color.clear.frame(width: side, height: side)
                    .anchorPreference(key: CueStandKey.self, value: .bounds) { CueStand(place: $0, room: room.size, orbit: orbit) }
                    .overlay { CueOrbitReach(orbit: orbit, side: side) { workspace.enter(task: $0.id) } }
                words.modifier(Settled(progress: workspace.cue.shown(.hold)))
            }
            .frame(width: room.size.width, height: room.size.height)
            // 几何正中看着偏低：小人比字重
            .offset(y: -room.size.height * Self.rise)
        }
        .onChange(of: works, initial: true) { old, new in orbit.follow(new, moves: old != new) }
    }

    private static let rise: CGFloat = 0.03
    /// 它脚下的云、绕着它的圈都在这一截里
    private static let gap: CGFloat = 44
    /// Cue 占这一栏几成宽：再宽，圈的两头就出了栏
    private static let share: CGFloat = 0.53

    /// 名牌上"几件工作中"数的那几件
    private var works: [CueOrbit.Work] {
        let board = services.sessionFeed.board
        return workspace.cue.now.items.filter(\.kind.isMoving).compactMap { item in
            item.task.map { CueOrbit.Work(id: $0, name: item.name, project: board.item($0)?.project) }
        }
    }

    private var words: some View {
        let words = orbit.pointed?.name ?? String(localized: "没有等你的事")
        return OnSky { palette in
            ZStack { Text(verbatim: words).font(Typography.heading).foregroundStyle(palette.ink).lineLimit(1).id(words).transition(.opacity) }
        }
        .padding(.horizontal, Spacing.panel)
        .animation(Motion.fade, value: words)
    }
}

/// Cue 从云里跳上来、落回去都要经过那句话待的地方：它快站定了话才露，它一动话先没。
private struct Settled: ViewModifier, Animatable {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View { content.opacity(max(0, (progress - Self.near) / (1 - Self.near))) }

    private static let near: CGFloat = 0.88
}

/// 圈上接指针与点按的那一层。那几颗一直在挪，不各放一颗钮：落下的那一刻按时刻算是哪颗（`CueOrbit.moon(at:in:)`）。
private struct CueOrbitReach: View {
    let orbit: CueOrbit
    let side: CGFloat
    let open: (CueOrbit.Moon) -> Void

    /// 圈比 Cue 那一格宽出多少
    private var margin: CGFloat { side * 0.46 }
    private var size: CGSize { CGSize(width: side, height: side) }

    var body: some View {
        Color.clear.contentShape(.rect)
            .onContinuousHover { if case .active(let point) = $0 { pointer(at: point) } else { pointer(at: nil) } }
            #if os(macOS)
            .presetPointer(pointer)
            #endif
            .gesture(SpatialTapGesture().onEnded { tap in moon(at: tap.location).map(open) })
            .padding(-margin)
            .accessibilityRepresentation {
                ForEach(orbit.moons.filter { !$0.leaving }) { moon in Button(moon.name) { open(moon) } }
            }
    }

    private func pointer(at point: CGPoint?) { orbit.point(at: point.flatMap(moon)) }

    private func moon(at point: CGPoint) -> CueOrbit.Moon? { orbit.moon(at: CGPoint(x: point.x - margin, y: point.y - margin), in: size) }
}

/// 没有等你的事时 Cue 待的那一格。
struct CueStand {
    let place: Anchor<CGRect>
    /// 它待的那一块多大：换了大小才算换地方；往外拉着换面时格子跟手，不算
    let room: CGSize
    let orbit: CueOrbit
}

struct CueStandKey: PreferenceKey {
    static let defaultValue: CueStand? = nil
    static func reduce(value: inout CueStand?, nextValue: () -> CueStand?) { value = value ?? nextValue() }
}
