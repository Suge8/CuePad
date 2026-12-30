import CueStore
import Synchronization
import SwiftUI

/// 墙上的一个文件夹：里面最近写的几条露着头，灵感拖过来就张开口接着。
struct FolderTile: View {
    let tile: WallTile
    /// 灵感能拖上来的墙才给。
    var aim: WallAim?
    @State private var hovering = false
    @Environment(Workspace.self) private var workspace
    #if os(iOS)
    @Environment(\.zoomNamespace) private var zoom
    #endif

    var body: some View {
        let card = tile.card
        #if os(macOS)
        let naming = workspace.line.ask?.card == card.id
        #else
        let naming = false
        #endif
        Button {
            workspace.unpacking = card.id
            workspace.open(card)
        } label: {
            FolderFace(tile: tile, opening: aim?.tile == card.id ? 1 : hovering ? FolderFace.peek : 0, naming: naming)
                .contentShape(.rect(cornerRadius: Radius.card))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("文件夹「\(card.body)」，\(tile.count) 条")
        }
        #if os(macOS)
        .buttonStyle(CardOpenStyle())
        .cardPresence(card.id, in: workspace)
        .answersHere(card.id)
        .onHover { hovering = $0 }
        .presetHover($hovering)
        #else
        .buttonStyle(PressStyle(.card))
        .zoomSource(card.id, in: zoom)
        .rowSwipes(.card(card, workspace: workspace), clipped: false)
        #endif
        .contextMenu { CardActions(card: card) }
    }
}

/// 两条正在叠成一个文件夹：装着它们的那只口袋原地变成新文件夹，再挪到自己的位置。
nonisolated struct FolderForming: Sendable {
    let folder: UUID
    let target: UUID
    let ideas: Set<UUID>
    /// 口袋在墙上哪里（`WallAim.space`）；减弱动态效果时没有，文件夹直接在自己的位置淡出来。
    let spot: CGPoint?

    /// 转场在渲染线程上求值，读的是加锁的这一份（同 `BoardDepartures`）。
    final class Current: Sendable {
        private let state = Mutex<FolderForming?>(nil)
        var value: FolderForming? {
            get { state.withLock { $0 } }
            set { state.withLock { $0 = newValue } }
        }
    }
}

@Observable final class FolderStacking {
    var forming: FolderForming? { didSet { current.value = forming } }
    @ObservationIgnored let current = FolderForming.Current()
}

extension FolderStacking {
    /// 墙上一格的来去：平时只淡；叠出来的文件夹从口袋那里来，装进去的几条当场就不在原处了。
    func transition(of tile: UUID) -> AnyTransition {
        if let forming, forming.folder == tile, let spot = forming.spot { return AnyTransition(FolderArrival(spot: spot)) }
        return AnyTransition(TileFade(tile: tile, current: current))
    }
}

nonisolated private struct FolderArrival: Transition {
    let spot: CGPoint

    nonisolated func body(content: Content, phase: TransitionPhase) -> some View {
        content.dealt(Dealing(from: spot, space: WallAim.space, spread: phase.isIdentity ? 1 : 0))
    }
}

/// 离开的那一刻才看是不是正被装走：懒加载的格子不认后来换的转场。
nonisolated private struct TileFade: Transition {
    let tile: UUID
    let current: FolderForming.Current

    nonisolated func body(content: Content, phase: TransitionPhase) -> some View {
        let packed = !phase.isIdentity && current.value?.ideas.contains(tile) == true
        content
            .opacity(phase.isIdentity ? 1 : 0)
            .transaction { if packed { $0.animation = nil } }
    }
}

/// 文件夹的面：后片、露头的几张纸、前片。`opening` 是口张开几成：指上去张一点，灵感拖到上面全张开。`naming`：正在它身上写名字（`LineSlot`），原来那行让开。
private struct FolderFace: View {
    let tile: WallTile
    var opening: CGFloat
    let naming: Bool
    @Environment(\.palette) private var palette
    @ScaledMetric(relativeTo: .body) private var height = NoteTile.height
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var small: Bool { sizeClass == .compact }
    #else
    private let small = false
    #endif

    static let peek: CGFloat = 0.4
    /// 从前往后每张纸歪多少度、左右挪宽的几成。
    private static let lean: [(angle: Double, shift: CGFloat)] = [(-2.5, -0.02), (3, 0.05), (-5, -0.05)]

    var body: some View {
        let papers = Array(tile.papers.enumerated())
        GeometryReader { box in
            let size = box.size
            ZStack(alignment: .bottom) {
                FolderBack().frame(height: size.height * FolderBack.share)
                ForEach(papers.reversed(), id: \.element.id) { place, paper in
                    let lean = Self.lean[place]
                    Peeking(entry: paper, titled: place == 0, small: small)
                        .frame(width: size.width * 0.8, height: size.height * 0.74)
                        .rotationEffect(.degrees(lean.angle * (1 + opening * 0.7)), anchor: .bottom)
                        .offset(
                            x: lean.shift * size.width * (1 + opening * 0.5),
                            y: size.height * (-0.105 - 0.062 * CGFloat(place) - opening * (0.085 + 0.037 * CGFloat(place))))
                        .transition(Motion.spatial(.offset(y: -size.height * 0.3).combined(with: .opacity)))
                }
                front.frame(height: size.height * (papers.isEmpty ? 0.7 : FolderFlap.share))
                    .rotation3DEffect(.degrees(-26 * opening), axis: (1, 0, 0), anchor: .bottom, perspective: 0.45)
            }
            .frame(width: size.width, height: size.height, alignment: .bottom)
        }
        .frame(height: height)
        .animation(Motion.nudge, value: opening)
        .animation(Motion.travel, value: tile.papers.map(\.id))
    }

    private var front: some View {
        FolderFlap(dip: tile.papers.isEmpty ? 0 : FolderFlap.dip)
            .overlay(alignment: .bottom) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.glyph) {
                    Text(tile.card.body).font(small ? Typography.secondaryBold : Typography.bodyStrong).foregroundStyle(palette.ink).lineLimit(1)
                    Spacer(minLength: 0)
                    Group {
                        if tile.card.isPinned { Image(.pin) }
                        if tile.count > 0 { Text(verbatim: "\(tile.count)").counting(tile.count) }
                    }
                    .font(small ? Typography.meta : Typography.secondary).foregroundStyle(palette.ink2)
                }
                .padding(small ? Spacing.group : Spacing.block)
                .opacity(naming ? 0 : 1)
            }
    }
}

struct FolderBack: View {
    static let share: CGFloat = 0.78
    @Environment(\.palette) private var palette

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.card)
        shape.fill(palette.folderBack).overlay(shape.strokeBorder(palette.hair))
    }
}

struct FolderFlap: View {
    static let share: CGFloat = 0.56
    static let dip: CGFloat = 9
    let dip: CGFloat
    @Environment(\.palette) private var palette

    var body: some View {
        let shape = FolderFront(dip: dip)
        shape.fill(LinearGradient(colors: [palette.folderLit, palette.folder], startPoint: .top, endPoint: .bottom))
            .elevation(palette.dark ? nil : .hover)
            .overlay { shape.stroke(palette.hair) }
    }
}

/// 露头的一张：有图露图，最前那张没图露标题，后面的只露纸边。
private struct Peeking: View {
    let entry: CardEntry
    let titled: Bool
    let small: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.block)
        VStack(alignment: .leading, spacing: 0) {
            if let image = entry.text.images.first {
                Thumbnail(hash: image, height: NoteTile.thumbnail, framed: false)
            } else if titled {
                Text(entry.text.label).font(small ? Typography.caption2Bold : Typography.metaBold).foregroundStyle(palette.ink).lineLimit(1)
                    .padding(.horizontal, small ? Spacing.item : Spacing.group).padding(.top, Spacing.item)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { shape.fill(palette.folderSheet).elevation(palette.dark ? nil : .hover) }
        .clipShape(shape)
        .overlay(shape.strokeBorder(palette.hair))
    }
}

/// 前片：上沿正中凹下去一道浅弯，露出里面的纸。
private nonisolated struct FolderFront: Shape {
    let dip: CGFloat

    func path(in rect: CGRect) -> Path {
        let corner = Radius.card, mid = rect.midX, span = rect.width * 0.23
        return Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.minY + corner))
            path.addQuadCurve(to: CGPoint(x: rect.minX + corner, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: mid - span, y: rect.minY))
            path.addCurve(to: CGPoint(x: mid, y: rect.minY + dip), control1: CGPoint(x: mid - span / 2, y: rect.minY), control2: CGPoint(x: mid - span / 2, y: rect.minY + dip))
            path.addCurve(to: CGPoint(x: mid + span, y: rect.minY), control1: CGPoint(x: mid + span / 2, y: rect.minY + dip), control2: CGPoint(x: mid + span / 2, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - corner, y: rect.minY))
            path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + corner), control: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - corner))
            path.addQuadCurve(to: CGPoint(x: rect.maxX - corner, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX + corner, y: rect.maxY))
            path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - corner), control: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}
