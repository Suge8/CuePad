import SwiftUI

/// 这一块占的高是对话的底部边距（`chatBottomInset`），最新一行停在它上方，看上去与上下排开一样。高记在这里、只往对话里传：卡升起时每帧都变，记在页上的话整页连同对话每帧重算。
/// 不上下排开（也不做成 iOS 底下那一栏）：那样回复框一变矮，对话的可见区就变高，贴着最新的整段对话跟着被拉下来——发出时回复框当下收起、
/// 发出的话要等写进库才到，中间那一两帧就是一下闪动；它一变高（卡升起）系统当帧挪对话、滚动区下一帧才跟上。
/// 浮着时可见区不变，边距由 `ChatScroll` 留到那句到了再一起收。
/// 这一块不铺整宽的底：铺一块页底色的话，对话在这一块上沿被一刀横着切掉，和卡、框的圆角不搭。Mac 上卡与框后面垫一块同宽的托底（`replyTray`），
/// 对话只从这一叠上沿的圆角两侧露出来；手机上回复框是玻璃、卡是纸，对话在它们周围清楚可见。
/// 键盘只经系统的安全区让，两页同一套：对话与这一块的底边是安全区底边，键盘弹出时就是键盘顶（第三方键盘长高、换键盘、下拖收起都由系统跟着键盘的动画走），
/// 这一块离键盘或安全区底边（Mac 是栏底）`Spacing.replyBottom`，各页不另加。键盘高在排版里量，不经焦点状态：外接键盘有焦点也没有软键盘。
/// 软键盘开着时点对话收起它（往下拖对话也收，`scrollDismissesKeyboard`）：系统键盘自己没有收起键。只看软键盘，外接键盘时点对话焦点留在输入框里，同 Mac。
/// 对话底下到回复框为止（`EndsUnderReply`）。对话顶上同一套：滑到页头的玻璃下面，只有状态栏那一条由窗口的模糊盖着（`StatusBarBlur`），不垫系统的顶部淡出（别的页由导航栏垫，`RouteView`）。
struct FloatingReply<Chat: View, Reply: View>: View {
    @ViewBuilder let chat: Chat
    @ViewBuilder let reply: Reply
    /// 这一块的高。量到之前不排对话（同一次更新里的下一遍排版就量到了，第一帧照样有对话）：对话第一次排就按它让出底边，
    /// 不先按 0 排一遍再挪——那样滚动区的读数在打开的那一帧里多变一次，赶上推入页面时导航栏那一遍，系统丢掉第三次（`ChatScroll`）。
    @State private var height: CGFloat?
    @State private var visible: CGFloat = .infinity
    @State private var keyboardUp = false
    @State private var flight = SendFlight()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottom) {
            if let height {
                chat.environment(\.chatBottomInset, height)
                    #if os(iOS)
                    .clipShape(EndsUnderReply(lift: Spacing.replyBottom + ComposerMetrics.slot / 2))
                    .scrollEdgeEffectHidden(true, for: .top)
                    .simultaneousGesture(TapGesture().onEnded {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }, isEnabled: keyboardUp)
                    #endif
            }
            GeometryReader { room in
                let page = room.bounds(of: .named(floatingReplyPage))?.maxY ?? room.size.height
                let keyboard = room.size.height - page, visible = page + room.safeAreaInsets.top
                reply
                    .padding(.bottom, Spacing.replyBottom)
                    .environment(\.chatHeight, visible)
                    .frame(maxWidth: .infinity)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                    .onChange(of: visible, initial: true) {
                        self.visible = visible
                        keyboardUp = keyboard > 0
                    }
                    .padding(.bottom, keyboard)
                    .frame(width: room.size.width, height: room.size.height, alignment: .bottom)
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .overlay { SendFlightLayer(flight: flight) }
        .environment(\.sendFlight, reduceMotion ? nil : flight)
        .coordinateSpace(.named(floatingReplyPage))
    }
}

nonisolated let floatingReplyPage = "FloatingReply.page"

#if os(iOS)
/// 对话滑到回复框的玻璃下面就到头，不从它下沿再露出来：回复框底下是手机底栏那排裸放的图形，或紧贴着的屏幕底边。
/// 那一刀切在回复框半高处，被玻璃挡着；上面与两侧照旧铺到屏幕边。
private nonisolated struct EndsUnderReply: Shape {
    let lift: CGFloat

    func path(in rect: CGRect) -> Path {
        let reach: CGFloat = 4096
        return Path(CGRect(x: rect.minX - reach, y: rect.minY - reach, width: rect.width + 2 * reach, height: rect.height + reach - lift))
    }
}
#endif

#if os(macOS)
extension View {
    func replyTray() -> some View { modifier(ReplyTray()) }
}

private struct ReplyTray: ViewModifier {
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content.background {
            UnevenRoundedRectangle(topLeadingRadius: Radius.field, topTrailingRadius: Radius.field)
                .fill(palette.desk)
                .padding(.bottom, -Spacing.replyBottom)
        }
    }
}
#endif

