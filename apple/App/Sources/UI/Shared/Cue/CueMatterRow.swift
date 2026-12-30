import CueStore
import SwiftUI

/// 动静里的一行：哪件事在上、小一档，到了哪在下、是这一行的重点，长了换行不截。换了项目时行首是它的封面、右头写名字，接着还是它的是一颗星。
/// 还在等他的，星大、发橙（行首是封面时占它一角），那句话也橙。时间 Mac 上悬停才看得见，位子一直留着。
struct CueMatterRow: View {
    let matter: CueMatter
    let project: Project?
    let waiting: Bool
    let flares: Int
    let rail: Rail
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var side = Self.cover
    #if os(macOS)
    @State private var hovered = false
    static let cover: CGFloat = 30
    /// 两行字连上下的空（系统字号）
    static let height: CGFloat = 46
    #else
    static let cover: CGFloat = 34
    static let height: CGFloat = 54
    #endif

    var body: some View {
        if let target = matter.target {
            Button { workspace.open(target) } label: { row }.buttonStyle(.row)
        } else {
            row
        }
    }

    private var row: some View {
        let stacks = typeSize.isAccessibilitySize
        return HStack(alignment: .top, spacing: Spacing.item) {
            mark.noteGlyph()
            VStack(alignment: .leading, spacing: Spacing.hair) {
                // 放不下时先让项目名（封面还在），再截任务名
                ViewThatFits(in: stacks ? [] : .horizontal) {
                    head(project, stacks: stacks)
                    head(nil, stacks: stacks)
                }
                .font(Typography.meta)
                Text(verbatim: matter.said).font(Typography.secondaryBold).foregroundStyle(waiting ? palette.waiting : palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, Spacing.glyph)
        .frame(minHeight: Self.height)
        .background(alignment: .leading) { RailStem(rail: rail).stroke(palette.ink3, lineWidth: 1).noteGlyph() }
        .animation(Motion.fade, value: waiting)
        .contentShape(.rect)
        #if os(macOS)
        .onHover { hovered = $0 }
        .animation(Motion.fade, value: hovered)
        #endif
        .accessibilityElement(children: .combine)
        .accessibilityValue(waiting ? Text("等你") : Text(verbatim: ""))
    }

    private func head(_ project: Project?, stacks: Bool) -> some View {
        let columns = stacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Spacing.item))
        let home = project.map { Text(verbatim: $0.name).foregroundStyle(palette.ink3).lineLimit(stacks ? 2 : 1) }
        return columns {
            Text(verbatim: matter.title).foregroundStyle(palette.ink2).lineLimit(stacks ? 2 : 1)
            if !stacks { Spacer(minLength: 0) }
            // Mac 的时间平时藏着：排在项目名左边，项目名照样贴着右沿
            #if os(macOS)
            time
            home
            #else
            home
            time
            #endif
        }
    }

    private var time: some View { NoteTime(date: matter.at).opacity(showsTime ? 1 : 0) }

    /// 星与名字那一行齐中，封面与两行字齐顶。
    @ViewBuilder private var mark: some View {
        if let project {
            ProjectCoverImage(project).frame(width: side, height: side).clipShape(.rect(cornerRadius: Radius.row))
                // 封面什么颜色都有：按星的形状挖开一圈，星落在天上，不压在画面上
                .mask { Rectangle().overlay(alignment: .bottomTrailing) { cornered(PixelStar.Halo()).blendMode(.destinationOut) }.compositingGroup() }
                .overlay(alignment: .bottomTrailing) { cornered(star(lit: true)) }
        } else {
            Text(verbatim: " ").font(Typography.meta).overlay { star(lit: waiting) }.readerHidden(true)
        }
    }

    /// 他回了：先亮完那一下再淡掉
    private func cornered(_ content: some View) -> some View {
        content.opacity(waiting ? 1 : 0).offset(x: Spacing.hair, y: Spacing.tight)
            .animation(waiting ? Motion.fade : Motion.fade.delay(Motion.Star.rise + Motion.Star.settle / 2), value: waiting)
    }

    private func star(lit: Bool) -> some View { PixelStar(lit: lit).modifier(Flare(count: flares)) }

    private var showsTime: Bool {
        #if os(macOS)
        hovered
        #else
        true
        #endif
    }
}

/// 天上的一颗像素星：从正中往外一格格暗下去。`lit` 是等他的那颗。
private struct PixelStar: View {
    let lit: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack {
            ForEach(0...Ring.reach, id: \.self) { ring in
                Ring(distance: ring).fill(lit ? palette.waiting : palette.ink).opacity(1 - Double(ring) / Double(Ring.reach + 1) * 0.75)
            }
        }
        .frame(width: Ring.side, height: Ring.side)
        .scaleEffect(lit ? 1 : 0.72)
    }

    /// 整颗星连外面一格
    struct Halo: View {
        var body: some View {
            ZStack { ForEach(0...Ring.reach, id: \.self) { Ring(distance: $0, spread: Ring.cell) } }.frame(width: Ring.side, height: Ring.side)
        }
    }

    /// 离正中几格的那一圈：四臂各一格，第一圈连四个斜角。每格四边各往外 `spread`。
    private nonisolated struct Ring: Shape {
        static let reach = 4, cell: CGFloat = 2, side = CGFloat(2 * reach + 1) * cell
        let distance: Int
        var spread: CGFloat = 0

        func path(in rect: CGRect) -> Path {
            var path = Path()
            func fill(_ x: Int, _ y: Int) {
                path.addRect(CGRect(x: rect.midX + (CGFloat(x) - 0.5) * Ring.cell, y: rect.midY + (CGFloat(y) - 0.5) * Ring.cell, width: Ring.cell, height: Ring.cell).insetBy(dx: -spread, dy: -spread))
            }
            guard distance > 0 else {
                fill(0, 0)
                return path
            }
            for (x, y) in [(distance, 0), (-distance, 0), (0, distance), (0, -distance)] { fill(x, y) }
            if distance == 1 { for (x, y) in [(1, 1), (1, -1), (-1, 1), (-1, -1)] { fill(x, y) } }
            return path
        }
    }
}

/// 亮一下就停。
private struct Flare: ViewModifier {
    let count: Int

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: 1.0, trigger: count) { $0.scaleEffect($1) } keyframes: { _ in
            CubicKeyframe(Motion.Star.peak, duration: Motion.Star.rise)
            SpringKeyframe(1, duration: Motion.Star.settle, spring: Motion.Spring.travel)
        }
    }
}
