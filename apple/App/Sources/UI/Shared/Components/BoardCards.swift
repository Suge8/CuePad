import CueStore
import SwiftUI

extension View {
    func boardCard(running: Bool = false) -> some View {
        modifier(BoardCardFrame(running: running))
    }

    func boardDim(project: UUID?) -> some View {
        #if os(macOS)
        modifier(BoardDim(project: project))
        #else
        self
        #endif
    }
}

private struct BoardCardFrame: ViewModifier {
    let running: Bool
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content.padding(.horizontal, TaskMetrics.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .paper(cornerRadius: Radius.card)
            .overlay { if running, Motion.loops { LoopLayer(kind: .aura(radius: Radius.card), color: palette.signature).allowsHitTesting(false) } }
            .contentShape(.rect(cornerRadius: Radius.card))
    }
}

#if os(macOS)
private struct BoardDim: ViewModifier {
    let project: UUID?
    @Environment(Workspace.self) private var workspace

    private static let dimmed = 0.35

    func body(content: Content) -> some View {
        let hovered = workspace.hoveredProject
        content
            .opacity(hovered.map { $0 == project } ?? true ? 1 : Self.dimmed)
            .animation(Motion.fade, value: hovered)
    }
}
#endif

struct BoardPin: View {
    @Environment(\.palette) private var palette

    var body: some View {
        Image(.pin).font(.system(size: TaskMetrics.cardGlyph)).foregroundStyle(palette.ink3).readerHidden(true)
    }
}

extension Workspace {
    /// 看板上写不写是哪个项目：只看一个项目时不写，页头已经说了
    func named(_ project: Project?) -> Project? { scopedProject == nil ? project : nil }
}

struct BoardProjectTag: View {
    let project: Project
    /// 名字前带项目的图标。行首已经有 Agent 图标的（进行中、等你）只写名字
    var marked = false
    var font = TaskMetrics.caption
    /// 截断了的名字贴哪一边
    var edge = Alignment.leading
    @ScaledMetric(relativeTo: .footnote) private var most = BoardCardMetrics.tagMax
    #if os(macOS)
    @Environment(Workspace.self) private var workspace
    #endif
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: Spacing.glyph) {
            if marked { ProjectGlyph(project: project, size: TaskMetrics.cardGlyph).padding(.horizontal, -ProjectGlyph.margin / 2) }
            Text(project.shownName).font(font).foregroundStyle(palette.ink3).lineLimit(1).truncationMode(.tail).fact()
        }
        // `BoardFoot` 放不下时给零宽：收到底、不画，不压住旁边的读数
        .frame(minWidth: 0, maxWidth: most, alignment: edge).clipped()
        .help(project.shownName)
        #if os(macOS)
        .onHover { workspace.hoverProject(project.id, $0) }
        .presetHover(Binding { false } set: { if $0 { workspace.hoverProject(project.id, true) } })
        #endif
    }
}

/// 末行右头写着哪个项目的一段字。`words` 把交给它的那一截接在句尾：看不见、和项目名一样宽，只有末行给项目名让开，别的行照样排满；截开头时也留得住。
struct BoardSigned<Words: View>: View {
    let project: Project?
    var font = TaskMetrics.caption
    @ViewBuilder let words: (Text) -> Words
    @State private var room: CGFloat = 0

    var body: some View {
        words(project == nil ? Text(verbatim: "") : Text(Image(size: CGSize(width: room, height: 1)) { _ in }))
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .trailingLastTextBaseline) {
                if let project {
                    BoardProjectTag(project: project, font: font, edge: .trailing).fixedSize()
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { room = $0 }
                }
            }
    }
}

#if os(macOS)
extension Workspace {
    /// 出去时还是它才清掉：指针从一处直接挪到另一处时，先进后出的顺序不定。
    func hoverProject(_ project: UUID, _ inside: Bool) {
        if inside { hoveredProject = project } else if hoveredProject == project { hoveredProject = nil }
    }
}
#endif

/// 拉丁词按词断——词里的连字符两边夹上不断行的记号（U+2060），"notes-edit"不拆成"notes- / edit"
/// （不换成不断行的连字符 U+2011：圆体里没有它，落到别的字体上两边多出空）；
/// 整个标题只是一个拉丁词（没有空格、没有汉字）时只排一行，放不下先收字距、再截断，不按字母折行。中文照常按字折，至多两行（辅助字号三行）。
/// 几个拉丁词里有一个比一行还长时系统仍会在词中间折：标题里少见，不为它另排。
/// 只写任务的标题（`TaskName.title`）：做的是其中一步时，步骤在标题下面自己一行（`BoardStep`），不接在标题后面一起折行。
struct BoardCardTitle: View {
    let title: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var lines: Int?

    init(_ title: String, lines: Int? = nil) { (self.title, self.lines) = (title, lines) }

    var body: some View {
        let text = title.textGlyphs
        Text(unwidowed: Self.joined(text))
            .lineLimit(Self.oneWord(text) ? 1 : lines ?? BoardCardMetrics.lines(typeSize))
            .allowsTightening(true)
    }

    private static func joined(_ text: String) -> String {
        guard text.contains("-") else { return text }
        let chars = Array(text)
        return chars.indices.map { index in
            chars[index] == "-" && index > 0 && index < chars.count - 1 && chars[index - 1].isLetterOrDigit && chars[index + 1].isLetterOrDigit
                ? "\u{2060}-\u{2060}" : String(chars[index])
        }.joined()
    }

    private static func oneWord(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { !$0.isWhitespace && !$0.unicodeScalars.contains { $0.properties.isIdeographic } }
    }
}

/// 卡上做的那一步：标题下面一行，比标题小一档、与标题同墨（是名字，不是旁注），放不下截断。
struct BoardStep: View {
    let step: String
    let ink: Color

    init(_ step: String, ink: Color) {
        self.step = step
        self.ink = ink
    }

    var body: some View {
        Text(verbatim: step.textGlyphs).font(TaskMetrics.caption).foregroundStyle(ink).lineLimit(1)
    }
}

/// 卡里分块的发丝线（等你卡里一步一块）。
struct BoardRule: View {
    @Environment(\.palette) private var palette

    var body: some View {
        Rectangle().fill(palette.hair).frame(height: 1).readerHidden(true)
    }
}

private extension Character {
    var isLetterOrDigit: Bool { isLetter || isNumber }
}

extension View {
    func boardFootHeight(_ height: CGFloat) -> some View { modifier(BoardFootHeight(height: height)) }
}

private struct BoardFootHeight: ViewModifier {
    let height: CGFloat
    @ScaledMetric(relativeTo: .footnote) private var scale = 1.0

    func body(content: Content) -> some View { content.frame(height: height * scale) }
}

/// 卡脚：左边项目名，右边读数。放不下时截断项目名，截到认不出就不写。
struct BoardFoot: Layout {
    private static let nameMin: CGFloat = 36

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let tag = subviews[0], facts = subviews[1]
        let wanted = tag.sizeThatFits(.unspecified).width
        let gap = wanted > 0 ? Spacing.item : 0
        let room = min(wanted, max(0, bounds.width - gap - facts.sizeThatFits(.unspecified).width))
        let width = room < wanted && room < Self.nameMin ? 0 : room
        tag.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: width, height: bounds.height))
        let used = width > 0 ? width + gap : 0
        facts.place(at: CGPoint(x: bounds.minX + used, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: bounds.width - used, height: bounds.height))
    }
}

struct BoardShot: View {
    let shot: CueShown
    let group: String
    var shape: DeliverableTile.Shape?
    let open: (PreviewOpening) -> Void

    var body: some View {
        DeliverableTile(
            preview: shot.preview, label: shot.look, shape: shape ?? .strip(height: Self.height), captioned: false, zoom: PreviewZoomKey(group: group, preview: shot.id)
        ) { _ in open(Self.opening(shot, group: group)) }
    }

    static func opening(_ shot: CueShown, group: String) -> PreviewOpening {
        PreviewOpening(preview: shot.preview, batch: [shot.preview], group: group, looks: [shot.id: shot.look])
    }

    #if os(macOS)
    private static let height: CGFloat = 28
    #else
    private static let height: CGFloat = 34
    #endif
}
