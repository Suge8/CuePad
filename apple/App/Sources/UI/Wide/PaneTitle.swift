import CueStore
import SwiftUI

/// 胶囊里名字前面那一级：点它去上一级的页。
struct PaneCrumb {
    let title: String
    let action: () -> Void
}

extension PaneCrumb {
    /// 这样东西所在的项目：点它去那个项目的页。
    @MainActor init?(_ project: Project?, in workspace: Workspace) {
        guard let project else { return nil }
        self.init(title: project.shownName) { workspace.select(.project(project.id)) }
    }

    /// 灵感所在的那一页：放在文件夹里是文件夹，否则是项目。
    @MainActor init?(_ idea: Card?, in workspace: Workspace) {
        guard let idea, let catalog = workspace.catalog else { return nil }
        guard let folder = catalog.folders.holding(idea) else { self.init(catalog.project(idea.projectID), in: workspace); return }
        self.init(title: folder.name) { workspace.select(.folder(folder.id)) }
    }
}

/// 胶囊里的格：胶囊四周只留 `inset`，里面每样东西是一格，格与格紧挨着、自己带左右的空，胶囊不再另垫。
/// 字是一颗药丸（左右各 `pad`）、图标是一个圆（`side`）；悬停底就是这一格，离胶囊的边一圈 `inset`，不会伸出去被圆角裁掉。
/// 不可点的记号贴着前一格，自己只带右边那一截 `pad`。
enum PaneCell {
    static let inset = Spacing.tight
    static let pad = Spacing.item
    static var side: CGFloat { Chrome.control - 2 * inset }
}

/// 宽屏每一块顶上那颗胶囊，全 App 只此一种，都在这一块的左上角：上一级 / 名字 · 记号 · 这一块直接可点的钮 · 收起，每样是一格（`PaneCell`）。
/// 名字是这一块的把手（`handle`）：按住拖进主区换位、并排（`WideDrop`）。这样东西自己的操作从名字出：Mac 上名字连箭头是一格，
/// 点一下、右键都出，按住拖出去是挪（`PaneGrip`）；iPad 的长按留给拎起，点名字后面的箭头出（系统菜单按下就弹，名字当菜单钮就拖不起来）。
struct PaneTitle<Items: View, Marks: View, Tools: View>: View {
    private let crumb: PaneCrumb?
    private let title: String
    private let step: String?
    private let nth: Int?
    private let handle: WideNavigation.Pane?
    private let close: (() -> Void)?
    private let menu: Items
    private let marks: Marks
    private let tools: Tools
    @Environment(\.wideWindowID) private var windowID
    @Environment(\.palette) private var palette
    #if os(macOS)
    @State private var hovered = false
    #endif

    init(
        crumb: PaneCrumb? = nil, title: String, step: String? = nil, nth: Int? = nil, handle: WideNavigation.Pane? = nil, close: (() -> Void)? = nil,
        @ViewBuilder menu: () -> Items = { EmptyView() }, @ViewBuilder marks: () -> Marks = { EmptyView() }, @ViewBuilder tools: () -> Tools = { EmptyView() }
    ) {
        self.crumb = crumb
        self.title = title
        self.step = step
        self.nth = nth
        self.handle = handle
        self.close = close
        self.menu = menu()
        self.marks = marks()
        self.tools = tools()
    }

    private var opens: Bool { Items.self != EmptyView.self }

    private var drag: PaneGrip.Drag? {
        guard let handle, let windowID, let column = DraggedColumn(windowID: windowID, handle) else { return nil }
        return (column, handle)
    }

    var body: some View {
        HStack(spacing: 0) {
            if let crumb {
                Button(action: crumb.action) {
                    Text(verbatim: crumb.title).emphasis(.regular).lineLimit(1)
                        .padding(.horizontal, PaneCell.pad).frame(height: PaneCell.side).pressFace(.capsule)
                }
                .buttonStyle(PressStyle(.control))
                .foregroundStyle(palette.ink3)
                Text(verbatim: "/").emphasis(.regular).foregroundStyle(palette.ink3).opacity(0.5).fixedSize().padding(.horizontal, Spacing.hair).readerHidden(true)
            }
            name
            marks
            HStack(spacing: 0) { tools }.labelStyle(.iconOnly).menuStyle(ButtonMenu()).buttonStyle(PaneToolStyle())
            if let close { PaneClose(action: close) }
        }
        .font(Typography.toolbarTitle)
        #if os(iOS)
        .dynamicTypeSize(...FloatingHeaderLayout.largestType)
        #endif
        .padding(.horizontal, PaneCell.inset)
        .frame(height: Chrome.control)
        .modifier(CapsuleSpan(pane: handle))
    }

    #if os(macOS)
    private var name: some View {
        HStack(spacing: Spacing.tight) {
            label
            if opens { Chevron(.expand).foregroundStyle(palette.ink3) }
        }
        .padding(.horizontal, PaneCell.pad).frame(height: PaneCell.side)
        .pressFace(.capsule).environment(\.buttonHovered, opens && hovered)
        .overlay {
            if opens || drag != nil {
                PaneGrip(title: title, drag: drag, actions: opens ? AnyView(menu.labelStyle(.titleAndIcon)) : nil) { hovered = $0 }
            }
        }
        .presetHover($hovered)
    }
    #else
    private var name: some View {
        HStack(spacing: 0) {
            label.padding(.leading, PaneCell.pad).padding(.trailing, opens ? 0 : PaneCell.pad).frame(height: PaneCell.side)
                .overlay { if let drag { PaneGrip(title: title, drag: drag) } }
            if opens {
                Menu { menu.labelStyle(.titleAndIcon) } label: {
                    Chevron(.expand).foregroundStyle(palette.ink3).padding(.horizontal, Spacing.glyph).frame(height: PaneCell.side).pressFace(.capsule)
                }
                .menuStyle(ButtonMenu()).buttonStyle(PressStyle(.inline))
                .accessibilityLabel(Text("\(title) 的操作"))
            }
        }
    }
    #endif

    /// 名字是一件事的（`TaskName`）时，做的那一步接在后面；宽不够先舍步骤名，留着第几步。
    @ViewBuilder private var label: some View {
        if let step, let nth {
            ViewThatFits(in: .horizontal) {
                label(TaskCopy.step(step, nth: nth))
                label(TaskCopy.step(nil, nth: nth))
                label(nil)
            }
        } else {
            label(step)
        }
    }

    private func label(_ step: String?) -> some View {
        Text(name: title, step: step, font: Typography.secondary, ink: palette.ink3).foregroundStyle(palette.ink).lineLimit(1).accessibilityAddTraits(.isHeader)
    }
}

/// 各块胶囊里的内容此刻多宽（`CapsuleSpan` 记，撤掉时清）；一个窗口一份（`WideFocus`）。交接的两颗胶囊各读对方的。
@Observable final class PaneCapsules {
    var widths: [WideNavigation.Pane: CGFloat] = [:]
}

/// 这一块的胶囊同哪一块的交接：它原地换下了那一块，或被那一块原地换下、还垫在底下。
private enum CapsuleHandoff {
    case replaces(WideNavigation.Pane)
    case replacedBy(WideNavigation.Pane)
}

private extension Workspace {
    /// 由胶囊自己来问，不按值放进这一块的环境：放进去的话，换块与落定时整页的字、钮、玻璃都跟着环境重算一遍。
    func handoff(of pane: WideNavigation.Pane) -> CapsuleHandoff? {
        if let index = panes.firstIndex(of: pane) { return leaving.last { $0.under == index }.map { .replaces($0.pane) } }
        guard let under = leaving.first(where: { $0.pane == pane })?.under, panes.indices.contains(under) else { return nil }
        return .replacedBy(panes[under])
    }
}

/// 原地换会话时两颗胶囊走同一条路：新的从旧的宽走到自己的宽，垫在底下的旧的从自己的宽走到新的宽，变短就缩、变长就伸。
/// 新块是盖在旧块上淡入的（`WideSlide.fadeIn`），淡的那一会儿两颗都看得见：只让新的走，旧的轮廓留在原处，看着是两个框、像跳了一下；
/// 一起走，两个轮廓一直重着，看到的是一颗胶囊在换宽、里面的字在换。
/// 走的只是胶囊，内容照自己的宽排在左边：多出的空在右边，还没长到的被胶囊裁掉。交接期间内容不接受更窄的宽（`fixedSize`）：
/// 外面是按胶囊此刻的宽来摆它的，照那个宽排的话名字先被压成省略号、再一点点放开；交接完窄块里的长名字照常截断。
private struct CapsuleSpan: ViewModifier {
    let pane: WideNavigation.Pane?
    @State private var arrived: CGFloat = 0
    @State private var left: CGFloat = 0
    @Environment(Workspace.self) private var workspace
    @Environment(\.paneCapsules) private var capsules

    func body(content: Content) -> some View {
        let own = pane.flatMap { capsules?.widths[$0] }, handoff = pane.flatMap(workspace.handoff)
        let from: CGFloat? = if case .replaces(let old)? = handoff { capsules?.widths[old] } else { nil }
        let toward: CGFloat? = if case .replacedBy(let new)? = handoff { capsules?.widths[new] } else { nil }
        SpanLayout(from: from, arrived: arrived, toward: toward, left: left) {
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    guard let pane, let capsules else { return }
                    let first = capsules.widths[pane] == nil
                    capsules.widths[pane] = width
                    // 量出自己的宽才知道是伸是缩
                    if first { withAnimation(from.flatMap { pace(from: $0, to: width) }) { arrived = 1 } }
                }
                .fixedSize(horizontal: handoff != nil, vertical: false)
        }
        .clipShape(.capsule)
        .glass(in: .capsule)
        // 新块的胶囊量出宽了才知道往哪走（比换块晚一帧）；点回这一块（又成了新的）就不再往别处走
        .onChange(of: toward) { _, toward in
            withAnimation(toward.flatMap { toward in own.flatMap { pace(from: $0, to: toward) } }) { left = toward == nil ? 0 : 1 }
        }
        .onDisappear { if let pane { capsules?.widths[pane] = nil } }
    }

    /// 伸与缩各有各的走法，新旧两颗算出来是同一个。旧块上的字随新块淡入（`Motion.Fade.duration`）就被盖掉，这是定死的：
    /// 伸：新字一直在，边跟在后面把它露出来，缓入缓出（`glide`）。
    /// 缩：边得赶在旧字淡完前扫过去、把它裁掉，起步就快（`nudge`）；照缓入缓出走，字先整段淡没了，剩一颗空胶囊在收，看着是闪了一下。
    private func pace(from: CGFloat, to: CGFloat) -> Animation? {
        to < from ? Motion.nudge : Motion.glide
    }
}

/// 只有一个子视图。这一层的宽：从 `from` 走到它的宽（`arrived`），再从那里走到 `toward`（`left`）；没有的那一头就是它自己的宽。不超过给的宽。
private struct SpanLayout: Layout {
    let from: CGFloat?
    var arrived: CGFloat
    let toward: CGFloat?
    var left: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(arrived, left) }
        set { (arrived, left) = (newValue.first, newValue.second) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews[0].sizeThatFits(proposal)
        var width = from.map { $0 + (size.width - $0) * arrived } ?? size.width
        if let toward { width += (toward - width) * left }
        return CGSize(width: min(width, proposal.width ?? .infinity), height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: proposal)
    }
}

/// 胶囊里的图标钮：钮、点开菜单的钮都是一格圆。
struct PaneToolStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(PaneToolFace()).modifier(PressFeedback(pressed: configuration.isPressed, kind: .control))
    }
}

private struct PaneToolFace: ViewModifier {
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content.font(Glyph.control).foregroundStyle(isEnabled ? palette.ink2 : palette.ink3)
            .frame(width: PaneCell.side, height: PaneCell.side)
            .pressFace(.circle)
    }
}

/// 一块最顶那一排：胶囊在左上角，这一块直接可点的钮挨着它，空着的那截按住拖窗口。
struct PaneHead<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.headInset) private var inset

    var body: some View {
        HStack(spacing: Spacing.item) {
            content
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
        .padding(inset).frame(height: Chrome.band)
        .windowDragArea()
    }
}

extension Workspace {
    /// 并排着：每一块的胶囊都带收起。单独一块的会话与页不带（在会话条上换）。
    var isSplit: Bool { panes.count > 1 }
}

extension View {
    /// 栏头在标题栏那一排，主区与 Cue 的托管视图不让标题栏自己拖（`ColumnHostingView`），空着的那截要按住拖窗口就自己挂；双击同标题栏（缩放窗口）。iOS 上什么都不做。
    @ViewBuilder func windowDragArea() -> some View {
        #if os(macOS)
        background { Color.clear.contentShape(.rect).gesture(WindowDragGesture()).allowsWindowActivationEvents(true) }
        #else
        self
        #endif
    }
}

struct PaneClose: View {
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            Image(.close).font(Glyph.small).foregroundStyle(palette.ink3)
                .frame(width: PaneCell.side, height: PaneCell.side)
                .pressFace(.circle)
        }
        .buttonStyle(PressStyle(.control))
        .help(Text("收起"))
        .accessibilityLabel(Text("收起"))
    }
}

/// 胶囊里一颗开关着的钮（预览、并排）：开着时图标是签名色、垫一块选中底。
struct HeadTool: View {
    let label: LocalizedStringResource
    let icon: Icon
    var on = false
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) { Image(icon).foregroundStyle(on ? palette.signature : palette.ink2) }
            .toggledOn(on)
            .help(Text(label))
            .accessibilityLabel(Text(label))
            .accessibilityAddTraits(on ? .isSelected : [])
    }
}

extension EnvironmentValues {
    @Entry var headInset = EdgeInsets(top: 0, leading: Spacing.page, bottom: 0, trailing: Spacing.page)
    @Entry var paneCapsules: PaneCapsules?
}

/// 点开盖在页上的规则、技能文件的栏头。名字后面那一行垫着最长的状态字：存着、存完来回换时胶囊不变宽。
struct LibraryFileHead: View {
    let file: LibraryFile
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        let library = workspace.library
        let draft = workspace.draft(of: file, in: library)
        PaneHead {
            PaneTitle(title: workspace.fileTitle(file, in: library), close: { workspace.close(.library(file)) }, marks: {
                ZStack(alignment: .leading) {
                    line(Dotted(library?.fileName(file), FileDraft.longestShownState)).hidden()
                    line(library?.detail(of: file, draft: draft) ?? Dotted())
                }
                .font(Typography.toolbarSubtitle)
                .foregroundStyle(draft?.state == .failed ? palette.failure : palette.ink3)
                .padding(.trailing, PaneCell.pad)
            }, tools: {
                #if os(iOS)
                HeadTool(label: "发往 Mac", icon: .send) { if let draft { Task { await draft.send() } } }
                    .disabled(draft?.unsent != true || draft?.conflicted == true)
                #endif
            })
            .help(library?.file(file).flatMap { library?.shown($0.textPath) } ?? "")
        }
    }

    private func line(_ text: Dotted) -> some View {
        HStack(spacing: Spacing.tight) {
            Image(.write).imageScale(.small).readerHidden(true)
            Text(text).lineLimit(1)
        }
    }
}
