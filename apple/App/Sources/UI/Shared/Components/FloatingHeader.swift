#if os(iOS)
import Synchronization
import SwiftUI

extension View {
    /// 页顶那一排全 App 只此一种（手机与 iPad、根页与推入页同一个）。画在哪由所在的地方定（`HeaderHost`），调用处不分。
    /// 推入页在系统导航栏里：中间与右边是导航栏里的两项，两项推入时就建好、一直在，标题与信息只在项里面换，让开也只是透明：推入转场期间系统不重建工具栏项，换项要等转场结束才显示；中间这一项不在时系统还会把标题当普通文字摆回中间。
    /// 页自己画的那一排（手机每格的根页、宽屏的搜索页）：从中间长出的面板（`GrowPanel`）只能在这里长，导航栏里的项按栏高摆、画不到栏外。
    /// `hidden` 时整排让开，占的高度不变，内容的边距不跟着变（会话页看历史时用，见 `ChatFollow.showsHeader`）；左缘右滑返回照常（`BarFade`）。给了 `reveal` 时让开的那一条仍接点按，点它整排一起回来。标题同时是读屏、返回菜单与多任务切换器里的名字。
    /// 中间那块玻璃随内容定宽，同一个标题下只长不缩（`Widening`）：第二行的字来回换（规则文件存没存上、灵感改于多久前、会话在不在同步）时玻璃与标题都不动，
    /// 只在头一次出现更长的那一下当帧长宽。标题换了（进展页换了项目）从新标题的宽重新算：短名字不留在长名字撑开的玻璃里。否决过（#36，数据都与 main 交替 3 轮，量的时候会话页的第二行还轮着写 Agent 的状态）：
    /// 玻璃连同字连续换宽——玻璃里每有一段动画主线程就连着忙一两秒，状态轮播时唤醒约为改前的三倍；
    /// 只在刷新最宽那一下带动画——系统导航栏在 SwiftUI 动画之外先把中间那一项撑到新宽，玻璃照样当帧到位；
    /// 状态行垫一行隐藏的最宽状态字、一打开就按终点宽排（同宽屏的 `LibraryFileHead`）——首次也不跳了，但玻璃常年顶到系统给的宽，状态轮播时渲染服务指令 +15%；
    /// 只长不缩但用几何读数写回下限——静置时渲染服务的指令多四成；玻璃铺满两侧圆钮之间；按最宽的样子固定占位。
    func floatingHeader<Detail: View, Trailing: View>(
        _ title: LocalizedStringResource, hidden: Bool = false, reveal: (() -> Void)? = nil,
        @ViewBuilder detail: () -> Detail, @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        modifier(FloatingHeader(
            title: title, hidden: hidden, reveal: reveal,
            center: TitleStack(title: title, detail: detail()).padding(.horizontal, Spacing.block).headerPiece().opacity(String(localized: title).isEmpty ? 0 : 1),
            trailing: trailing()))
    }

    func floatingHeader<Items: View, Detail: View, Trailing: View>(
        _ title: LocalizedStringResource, hidden: Bool = false, reveal: (() -> Void)? = nil,
        @ViewBuilder menu: () -> Items, @ViewBuilder detail: () -> Detail, @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        let items = menu()
        return modifier(FloatingHeader(
            title: title, hidden: hidden, reveal: reveal,
            // 菜单是盖在标题上的一层透明钮，不当标题的容器：`Menu` 只按标签想要的宽排，导航栏给的宽传不到标签里，
            // 标题在它里面时这块玻璃不认两边的钮，长标题、长状态会伸到返回钮与右边的钮底下；标签的大小也得明着给。
            // 玻璃也因此不在菜单钮里：系统给菜单钮的框只有 36 高，收起的那段动画会把 44 高的玻璃上下各裁掉一截。
            center: TitleStack(title: title, opens: true, detail: detail()).padding(.horizontal, Spacing.block)
                .frame(height: FloatingHeaderLayout.height)
                .overlay {
                    GeometryReader { box in
                        Menu { items } label: { Color.clear.frame(width: box.size.width, height: box.size.height) }.accessibilityLabel(Text(title))
                    }
                }
                .headerPiece()
                .opacity(String(localized: title).isEmpty ? 0 : 1),
            trailing: trailing()))
    }

    func floatingHeader<Center: View, Trailing: View>(_ title: LocalizedStringResource, @ViewBuilder center: () -> Center, @ViewBuilder trailing: () -> Trailing) -> some View {
        modifier(FloatingHeader(title: title, hidden: false, reveal: nil, center: center(), trailing: trailing()))
    }

    /// 会从这一排长开成面板的页头（Cue 的名牌，`GrowPanel`）：两侧的钮由它自己摆（`HeadSides`），长开时撤掉。
    func floatingHeader<Panel: View>(_ title: LocalizedStringResource, height: CGFloat, @ViewBuilder panel: () -> Panel) -> some View {
        modifier(FloatingHeader(title: title, hidden: false, reveal: nil, height: height, hasPanel: true, center: panel(), trailing: EmptyView()))
    }

    func floatingHeader<Trailing: View>(_ title: LocalizedStringResource, detail: Dotted? = nil, @ViewBuilder trailing: () -> Trailing) -> some View {
        floatingHeader(title, detail: { HeaderDetail(text: detail) }, trailing: trailing)
    }

    func floatingHeader(_ title: LocalizedStringResource, detail: Dotted? = nil) -> some View {
        floatingHeader(title, detail: detail) { EmptyView() }
    }

    func headerPiece() -> some View { modifier(HeaderPiece()) }
}

enum HeaderHost: Equatable {
    case navigationBar
    case page
    case panel
    case column
}

extension EnvironmentValues {
    @Entry var headerHost = HeaderHost.navigationBar
    @Entry var headerGivesWay = false
    @Entry var headerGrown = false
    /// 导航栏里标题那两行最宽到多少：系统给中间那一项的提议不带宽度（随它多宽，菜单的标签也是），`frame(maxWidth:)` 对这种提议不设限，只能在标题自己排版时封顶
    @Entry var headerTitleLimit: CGFloat?
    /// 页头自己画时在内容顶上让出的高。UIKit 的滚动视图只认系统导航栏，看不到 SwiftUI 的安全区，铺到页头底下的 UIKit 正文按它垫顶
    @Entry var headerClearance: CGFloat = 0
}

nonisolated enum FloatingHeaderLayout {
    static let height: CGFloat = 44
    /// 手机每格根页的那一排（页自己画，`HeaderHost.page`）一样高，取 Cue 名牌的高：左上角拉侧栏的钮在三格里是同一处，换格时不动
    static let root: CGFloat = 56
    static let margin = Spacing.page
    static let slot = height + 8
    static let largestType = DynamicTypeSize.xxLarge
}

private struct FloatingHeader<Center: View, Trailing: View>: ViewModifier {
    let title: LocalizedStringResource
    let hidden: Bool
    let reveal: (() -> Void)?
    var height = FloatingHeaderLayout.height
    var hasPanel = false
    let center: Center
    let trailing: Trailing
    @State private var grown = false
    @State private var pageWidth: CGFloat?
    @Environment(\.headerHost) private var host
    @Environment(Workspace.self) private var workspace
    @Environment(ModalHost.self) private var modals: ModalHost?

    func body(content: Content) -> some View {
        let covered = modals?.modal?.inPage == true
        Group {
            switch host {
            case .column:
                content
                    .safeAreaPadding(.top, Bars.contentGap)
                    .underHead(height)
                    .readerHidden(covered)
            case .page, .panel:
                let bar = PageBar(height: row, sides: !hasPanel, trailing: trailing.modifier(Yield(hidden: hidden)).readerHidden(covered)) {
                    middle.modifier(Yield(hidden: hidden)).readerHidden(covered && !grown).background { revealer(.capsule) }
                        .frame(minHeight: hasPanel ? nil : row)
                }
                .onPreferenceChange(Grown.self) { grown = $0 }
                if hasPanel {
                    // 原生栏外的按钮接不到点按；会展开的页头始终留在页面浮层，只让出收起高度。
                    content
                        .safeAreaPadding(.top, Bars.contentGap)
                        .underHead(row)
                        .readerHidden(covered)
                        .overlay(alignment: .top) { bar }
                } else {
                    content
                        .safeAreaPadding(.top, Bars.contentGap)
                        .readerHidden(covered)
                        .safeAreaBar(edge: .top, spacing: 0) { bar }
                }
            case .navigationBar:
                content
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        // 中间这一项一直在：不在时系统会把标题当普通文字摆回中间。
                        // 系统不给这一项限宽（内容多宽它多宽，长标题伸出屏外、压住两侧的钮）：按页宽让出两侧各一颗钮，放不下的标题截尾
                        ToolbarItem(placement: .principal) {
                            middle.environment(\.headerTitleLimit, pageWidth.map { max(0, $0 - 2 * (FloatingHeaderLayout.margin + FloatingHeaderLayout.slot + Spacing.block)) })
                        }
                            .sharedBackgroundVisibility(.hidden)
                        if Trailing.self != EmptyView.self {
                            // 成组：单个 ToolbarItem 里放几颗钮，系统只留第一颗
                            ToolbarItemGroup(placement: .primaryAction) { trailing }
                        }
                    }
                    // 让开是整条导航栏一起淡（返回钮、中间、右边连同系统给的玻璃）；它淡到看不见就不接点按，点让开的那一条唤出由内容顶上这一条接
                    .background { BarFade(hidden: hidden) }
                    .overlay(alignment: .top) { revealer(.rect).ignoresSafeArea(edges: .top).frame(height: 0) }
            }
        }
        .navigationTitle(Text(verbatim: String(localized: title)))
        .environment(\.headerClearance, host == .navigationBar ? 0 : clearance)
        .environment(\.headerGivesWay, host != .panel && host != .column && workspace.noticeOnHead)
        .animation(NoticeBanner.giveWay(workspace.noticeOnHead), value: workspace.noticeOnHead)
    }

    private var row: CGFloat { host == .page ? max(height, FloatingHeaderLayout.root) : height }

    private var clearance: CGFloat { row + Bars.contentGap }

    private var middle: some View {
        HStack(spacing: Spacing.item) { center }
    }

    @ViewBuilder private func revealer(_ shape: some Shape) -> some View {
        if hidden, let reveal {
            Color.clear.contentShape(shape).onTapGesture(perform: reveal).transition(.identity).readerHidden(true)
        }
    }
}

struct Grown: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// 否决过：藏返回钮（`navigationBarBackButtonHidden`、`hidesBackButton`）连带关掉左缘右滑返回；藏整条栏（`toolbarVisibility(.hidden)`）
/// 改安全区、内容跳一下，左缘右滑也跟着停；返回钮的系统玻璃不认 `sharedBackgroundVisibility`，藏不掉，留一块空玻璃。
/// 导航栏是整个栈共用的：这一页走开（推入下一页、返回，含左缘右滑的那一段）就放回不透明，转场取消回来再按 `hidden` 淡回去。
/// 让开不淡到 0（`away`）：透明度正好是 0 的导航栏，系统当它不占位、把它那一截安全区收回去（iOS 27 实测，0.005 就不收），
/// 页的可见区高出一截、滚动位置也被系统挪一下。会话页的页头跟着"贴没贴着最新"让开（`ChatFollow.showsHeader`），贴没贴着又按可见区算：
/// 手指在最新处附近拖时，让开→可见区变高→又算贴着→回来→可见区变矮→又算离开，一次排版里来回翻、永不收敛，主线程卡死到被系统结束（真机 5 次）。
private struct BarFade: UIViewControllerRepresentable {
    let hidden: Bool

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) { controller.hidden = hidden }

    final class Controller: UIViewController {
        var hidden = false {
            didSet { if hidden != oldValue { apply(animated: true) } }
        }
        private var onTop = false
        /// 让开时的透明度：不到 0.01 的视图系统不让它接点按（UIView 的文档），点让开的那一条落到内容上；不为 0，见上。
        private static let away: CGFloat = 0.005

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            onTop = true
            apply(animated: false)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            onTop = false
            guard let bar = navigationController?.navigationBar else { return }
            bar.accessibilityElementsHidden = false
            if let coordinator = transitionCoordinator {
                coordinator.animate { _ in bar.alpha = 1 }
            } else {
                bar.alpha = 1
            }
        }

        private func apply(animated: Bool) {
            guard onTop, let bar = navigationController?.navigationBar else { return }
            bar.accessibilityElementsHidden = hidden
            let alpha: CGFloat = hidden ? Self.away : 1
            DebugHooks.barFaded(hidden, navigation: navigationController)
            guard animated else { return bar.alpha = alpha }
            Motion.Fade.animate { bar.alpha = alpha }
        }
    }
}

private struct Yield: ViewModifier {
    let hidden: Bool

    func body(content: Content) -> some View {
        content
            .opacity(hidden ? 0 : 1)
            .animation(Motion.fade, value: hidden)
            .allowsHitTesting(!hidden)
            .readerHidden(hidden)
    }
}

/// 整排的玻璃（两侧圆钮、中间那几块、长开的面板）在同一个玻璃容器里：彼此取样，名牌长开盖过侧栏钮时两块相融，不是玻璃叠玻璃。
/// 容器里的玻璃都挂在内容本身上（`glass`、`glassCircle`）：挂在空背景上的会被容器合成到字上面。相融的距离比相邻两块之间的缝小，静止时各是各的。
/// 两边让到 `headInset`：iPad 会话条藏起时，顶上那排浮着的钮压在主区左上，中间那块在让出后的宽里居中。
private struct PageBar<Middle: View, Trailing: View>: View {
    let height: CGFloat
    let sides: Bool
    let trailing: Trailing
    @ViewBuilder let middle: Middle
    @Environment(\.headInset) private var inset

    var body: some View {
        GlassEffectContainer(spacing: Spacing.tight) {
            ZStack(alignment: .top) {
                if sides { HeadSides(height: height) { trailing } }
                middle
            }
        }
        .padding(.leading, inset.leading)
        .padding(.trailing, inset.trailing)
    }
}

/// 页自己画的那一排两侧的圆钮：手机每格的根页（`HeaderHost.page`）左边都是拉侧栏的那一颗，右边是这一页自己的钮。
struct HeadSides<Trailing: View>: View {
    let height: CGFloat
    @ViewBuilder let trailing: Trailing
    @Environment(\.headerHost) private var host

    var body: some View {
        HStack {
            if host == .page { SidebarButton() }
            Spacer(minLength: Spacing.item)
            trailing
        }
        .glassCircle()
        .frame(height: height)
    }
}

private struct HeaderPiece: ViewModifier {
    @Environment(\.headerGivesWay) private var givesWay
    @Environment(\.headerGrown) private var grown

    func body(content: Content) -> some View {
        let piece = content.dynamicTypeSize(...FloatingHeaderLayout.largestType).frame(height: FloatingHeaderLayout.height)
        Group {
            if grown { piece } else { piece.glass(in: .capsule) }
        }
        .contentShape(.capsule)
        .opacity(givesWay && !grown ? 0 : 1)
    }
}

/// 顶栏文字保持身份：按说明的句式重建整组会把没变的标题一起淡空，玻璃上只剩近黑的字影。
/// 说明的数字过渡由 `HeaderDetail` 自己处理，不更换标题与布局容器。
private struct TitleStack<Detail: View>: View {
    let title: LocalizedStringResource
    var opens = false
    let detail: Detail
    @Environment(\.palette) private var palette
    @Environment(\.headerTitleLimit) private var limit
    @State private var widest = Widening.Widest()

    var body: some View {
        Widening(widest: widest, title: String(localized: title), limit: limit ?? .infinity) {
            VStack(spacing: Spacing.hair) {
                HStack(spacing: Spacing.tight) {
                    Text(verbatim: String(localized: title)).font(Typography.toolbarTitlePaired).foregroundStyle(palette.ink).lineLimit(1)
                    if opens { Chevron(.expand).foregroundStyle(palette.ink3) }
                }
                detail
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// 顶栏中间那块在同一个标题下只长不缩：排过的最宽记在引用里，排版时直接取，不经几何读数、不写状态（那样多一遍排版，渲染服务静置时每帧多忙四成，#36）。
private struct Widening: Layout {
    let widest: Widest
    let title: String
    let limit: CGFloat

    /// Layout 要 Sendable；排版其实都在主线程，锁只为过编译器的隔离检查，不争用。
    nonisolated final class Widest: Sendable {
        private let seen = Mutex<(title: String, width: CGFloat)>(("", 0))

        func grow(_ width: CGFloat, under title: String) -> CGFloat {
            seen.withLock { seen in
                seen = (title, seen.title == title ? max(seen.width, width) : width)
                return seen.width
            }
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let size = child.sizeThatFits(ProposedViewSize(width: min(proposal.width ?? limit, limit), height: proposal.height))
        let width = min(widest.grow(size.width, under: title), proposal.width ?? .infinity, limit)
        return CGSize(width: width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
                              proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

struct HeaderDetail: View {
    let text: Dotted?
    @Environment(\.palette) private var palette

    var body: some View {
        Group {
            if let text {
                (text.isEmpty ? Text(" ") : Text(text)).font(Typography.toolbarSubtitle).foregroundStyle(palette.ink3).lineLimit(1).rollingCount(text)
            }
        }
    }
}
#endif
