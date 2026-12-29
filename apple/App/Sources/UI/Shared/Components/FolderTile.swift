import CueStore
import SwiftUI

/// 墙上的一个文件夹：最近放进去的几条露着头，灵感拖过来就张开口接着。
struct FolderTile: View {
    let tile: WallTile
    @State private var aimed = false
    @State private var hovering = false
    @Environment(Workspace.self) private var workspace
    @Environment(\.cardDrags) private var drags
    #if os(iOS)
    @Environment(\.zoomNamespace) private var zoom
    #endif

    var body: some View {
        let card = tile.card
        Button {
            workspace.unpacking = card.id
            workspace.open(card)
        } label: {
            FolderFace(tile: tile, opening: aimed ? 1 : hovering ? FolderFace.peek : 0)
                .contentShape(.rect(cornerRadius: Radius.card))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("文件夹「\(card.body)」，\(tile.count) 条")
        }
        #if os(macOS)
        .buttonStyle(CardOpenStyle())
        .cardPresence(card.id, in: workspace)
        .onHover { hovering = $0 }
        .presetHover($hovering)
        #else
        .buttonStyle(PressStyle(.card))
        .zoomSource(card.id, in: zoom)
        .rowSwipes(.card(card, workspace: workspace), clipped: false)
        #endif
        .contextMenu { CardActions(card: card) }
        .cardDrop(isEnabled: drags?.current?.idea != nil, hover: { aimed = $0 != nil }) { dragged, _ in
            if let idea = dragged.idea { workspace.move([idea], to: .folder(card.id)) }
        }
        .sensoryFeedback(.selection, trigger: aimed) { $1 }
    }
}

/// 文件夹的面：后片、露头的几张纸、前片。`opening` 是口张开几成：指上去张一点，灵感拖到上面全张开。
private struct FolderFace: View {
    let tile: WallTile
    var opening: CGFloat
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
                RoundedRectangle(cornerRadius: Radius.card).fill(palette.folderBack)
                    .overlay(RoundedRectangle(cornerRadius: Radius.card).strokeBorder(palette.hair))
                    .frame(height: size.height * 0.78)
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
                front.frame(height: size.height * (papers.isEmpty ? 0.7 : 0.56))
                    .rotation3DEffect(.degrees(-26 * opening), axis: (1, 0, 0), anchor: .bottom, perspective: 0.45)
            }
            .frame(width: size.width, height: size.height, alignment: .bottom)
        }
        .frame(height: height)
        .animation(Motion.nudge, value: opening)
        .animation(Motion.travel, value: tile.papers.map(\.id))
    }

    private var front: some View {
        let shape = FolderFront(dip: tile.papers.isEmpty ? 0 : 9)
        return shape.fill(LinearGradient(colors: [palette.folderLit, palette.folder], startPoint: .top, endPoint: .bottom))
            .elevation(palette.dark ? nil : .hover)
            .overlay { shape.stroke(palette.hair) }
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
            }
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
