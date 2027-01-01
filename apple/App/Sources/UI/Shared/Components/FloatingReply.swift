import SwiftUI

/// 这一块占的高是对话的底部边距（`ReplySeat.open`），最新一行停在它上方，看上去与上下排开一样。高记在这里（`ReplySeat`）：卡升起时每帧都变，记在页上的话整页连同对话每帧重算。
/// 不上下排开（也不做成 iOS 底下那一栏）：那样回复框一变矮，对话的可见区就变高，贴着最新的整段对话跟着被拉下来——发出时回复框当下收起、
/// 发出的话要等写进库才到，中间那一两帧就是一下闪动；它一变高（卡升起）系统当帧挪对话、滚动区下一帧才跟上。
/// 浮着时可见区不变，边距由 `ChatScroll` 留到那句到了再一起收。
/// 往上翻时回复框收成短胶囊，边距照它展开着的高留着（加上它让出的，`ReplyParts.shrunk`），只有跟着它上沿走的（`ReplySeat.height`）往下让。
/// 收不收看离最新处多远：边距也跟着收的话最新处跟着上移，刚滚开的又算贴着，胶囊当场弹回去，草稿几行就要多滚几行才收得起来。
/// 比正文两边各宽出框里的字缩进的那么多（`width`）：框里的字与正文同一条竖线起，正文里的图从它底下过、边不落在圆角上。窄的地方离边 `Spacing.replySide`。
/// 三端都是玻璃，对话从它底下过去，要在上面读字，用厚的那一档（`GlassDepth`）；这一块不铺实底：铺满宽的话对话在上沿被一刀横着切掉，铺成与框同宽的圆角块，图从两个圆角外露出来是两道黑边。
/// 框以下淡成页底色：宽屏的纸上由 `replyFloor`，手机上由底栏那一截（`NarrowFloor`）。
/// 键盘只经系统的安全区让，两页同一套：对话与这一块的底边是安全区底边，键盘弹出时就是键盘顶（第三方键盘长高、换键盘、下拖收起都由系统跟着键盘的动画走），
/// 这一块离键盘或安全区底边（Mac 是栏底）`Spacing.replyBottom`，各页不另加。键盘高在排版里量，不经焦点状态：外接键盘有焦点也没有软键盘。
/// 软键盘开着时点对话收起它（往下拖对话也收，`scrollDismissesKeyboard`）：系统键盘自己没有收起键。只看软键盘，外接键盘时点对话焦点留在输入框里，同 Mac。
/// 对话顶上：从页头的玻璃底下过去，一直到窗口顶；手机与 iPad 在状态栏那一条里淡掉（`fadesAtPageEnds`）。不垫系统的顶部淡出（别的页由导航栏垫，`RouteView`）。
struct FloatingReply<Chat: View, Reply: View>: View {
    /// 软键盘开着时点对话收不收它：对话那一块里自己有字在改时不收，点的可能就是那段字
    var resigns: () -> Bool = { true }
    @ViewBuilder let chat: Chat
    @ViewBuilder let reply: Reply
    /// 这一块的高。量到之前不排对话（同一次更新里的下一遍排版就量到了，第一帧照样有对话）：对话第一次排就按它让出底边，
    /// 不先按 0 排一遍再挪——那样滚动区的读数在打开的那一帧里多变一次，赶上推入页面时导航栏那一遍，系统丢掉第三次（`ChatScroll`）。
    /// 这一页自己还是 0 宽时量的不算（iPad 上新摆进来的一块头一遍就是）：对话会整段按一字一行排一遍，短句也被当成要折起来的，多出的钮收走后底下空着一截。
    @State private var seat: ReplySeat?
    @State private var keyboardUp = false
    @State private var path = SendPath()

    private static var width: CGFloat { Spacing.reading - 2 * (Spacing.page - ComposerMetrics.textLead) }

    var body: some View {
        ZStack(alignment: .bottom) {
            if let seat {
                chat.environment(\.replySeat, seat)
                    #if os(iOS)
                    .fadesAtPageEnds()
                    .scrollEdgeEffectHidden(true, for: .top)
                    .simultaneousGesture(TapGesture().onEnded {
                        guard resigns() else { return }
                        UIApplication.shared.dropKeyboard()
                    }, isEnabled: keyboardUp)
                    #endif
            }
            GeometryReader { proxy in
                let page = proxy.bounds(of: .named(floatingReplyPage))?.maxY ?? proxy.size.height
                let keyboard = proxy.size.height - page, visible = page + proxy.safeAreaInsets.top
                reply
                    .frame(maxWidth: Self.width)
                    .padding(.horizontal, Spacing.replySide)
                    .yieldsToLine()
                    .padding(.bottom, Spacing.replyBottom)
                    .environment(\.chatHeight, visible).environment(\.replyRoom, page - Spacing.replyBottom)
                    .environment(\.glassDepth, .thick)
                    .frame(maxWidth: .infinity)
                    .backgroundPreferenceValue(ReplyParts.Key.self) { parts in
                        Color.clear.onGeometryChange(for: ReplySeat.Size?.self) { [laid = proxy.size.width > 0] in
                            laid ? ReplySeat.Size(height: $0.size.height, parts: parts) : nil
                        } action: { size in
                            guard let size else { return }
                            if let seat { seat.settle(size) } else { seat = ReplySeat(size) }
                        }
                    }
                    .onChange(of: keyboard > 0, initial: true) { keyboardUp = $1 }
                    .padding(.bottom, keyboard)
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottom)
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .overlay { LandingLayer(path: path) }
        .environment(\.sendPath, path)
        .coordinateSpace(.named(floatingReplyPage))
    }
}

nonisolated let floatingReplyPage = "FloatingReply.page"

/// 回复那一块此刻多高。不经环境的值传：值一变，对话里每段字都要醒来核对一遍；经它就只有读了的那几处更新。
@Observable final class ReplySeat {
    /// 与里面几样各占多少：一次量好、一次换上。分两次到的话，对话先看见边距变了、还不知道是谁变的，就当场归了位
    nonisolated struct Size: Equatable {
        var height: CGFloat = 0
        var parts = ReplyParts()
        var open: CGFloat { height + parts.shrunk }
    }

    private var size: Size
    /// 不算水滴让出的高。另记一份：只读它的，水滴来去时不醒
    private var bare: CGFloat

    static let none = ReplySeat(Size())

    fileprivate init(_ size: Size) { (self.size, bare) = (size, size.open - size.parts.drops) }

    /// 对话的末尾让多高
    var open: CGFloat { size.open }
    /// 与对话叠着的那几面让多高：藏着时不给水滴让，水滴来去只重排露着的。滚动条也照藏着的
    func open(shown: Bool) -> CGFloat { shown ? open : bare }
    /// 跟着它上沿走的（两步、选字的那一条）让多高
    var height: CGFloat { size.height }
    /// 水滴让出的高
    var drops: CGFloat { size.parts.drops }

    fileprivate func settle(_ next: Size) {
        size = next
        let next = open - drops
        if bare != next { bare = next }
    }
}

nonisolated struct ReplyParts: Equatable {
    /// 回复框收成短胶囊，比展开着矮了多少
    var shrunk: CGFloat = 0
    /// 水滴让出的高。它变了对话整段滑过去；回复框、卡自己变高变矮的，对话当场跟着（`ChatScroll.take`）
    var drops: CGFloat = 0

    struct Key: PreferenceKey {
        static let defaultValue = ReplyParts()
        static func reduce(value: inout ReplyParts, nextValue: () -> ReplyParts) {
            let next = nextValue()
            value = ReplyParts(shrunk: value.shrunk + next.shrunk, drops: value.drops + next.drops)
        }
    }
}

extension EnvironmentValues {
    @Entry var replySeat = ReplySeat.none
    /// 回复那一块最高能到多高：从页头底下到它自己的底边
    @Entry var replyRoom: CGFloat = .infinity
}

extension View {
    /// 宽屏的纸上：对话从玻璃底下透上来，往下很快淡成页底色，卡与框之间、框下面不露出被切成半行的字。
    func replyFloor() -> some View { modifier(ReplyFloor()) }
}

private struct ReplyFloor: ViewModifier {
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content.background(alignment: .top) {
            if workspace.layout == .wide {
                VStack(spacing: 0) {
                    LinearGradient(stops: .fade(in: palette.desk, steep: 4), startPoint: .top, endPoint: .bottom).frame(height: Self.fades)
                    palette.desk
                }
                .padding(.top, Radius.field).padding(.bottom, -Spacing.replyBottom).ignoresSafeArea(edges: .bottom)
                .allowsHitTesting(false)
            }
        }
    }

    private static let fades: CGFloat = 48
}
