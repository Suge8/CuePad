import SwiftUI

/// 按离开那一刻的它推出来，不在它每变一次时写状态——内容一帧里连着到几条（同步带回积压、Cue 连说几句）时，每变一次都写的话一帧里更新好几遍。
/// 本机正在和 iCloud 对（`holding`，回到前台、刚打开时拉到的积压一页页地到）时，贴着最新也先不跟：新的长在可见区下面、看着的不动，
/// 对完再一次滑上来——一页一滑的话整段对话一路往下闪。自己发出一句、点"回到最新"照常立刻去。
///
/// 对话不用懒加载栈、只排最近几条（`Conversation` 的窗口）：懒加载栈的总高与偏移都是按估计高度推出来的，回答高矮悬殊时
/// 底部锚定会落在内容外、整页空白（WWDC26「Dive into lazy stacks」也说绝对偏移不可靠）；整段排开位置是确定的，
/// 打开时的底部锚点就是最新处。没贴着最新时，正在读的那一条在内容里挪了（往上翻快到头时上面再排开一段、空白段换成真的、改宽重排）就当场把可见区跟过去，
/// 正在读的不动（`ChatAnchor`、`ContentLift.scroll`）。
///
/// 不满一屏时整段贴着底，也是自己排满一屏（见 `body`），滚动位置只有这里在放。不用系统的短内容对齐（`defaultScrollAnchor(_:for: .alignment)`）：
/// 它拿内容边距垫，长过一屏时撤掉边距、连滚动位置一起挪，比这里当场放的晚一步生效，两个抢着放：正在看的被甩到底，刚跳到的那一条又退回开头，发出的那句停在屏外。
///
/// 栏的边距只能是滚动区自己的边（`safeAreaPadding`），不能是内容外面的 padding 或居中的框：滚到末尾（`toEnd`）时滚动区把末尾那一行对回可见区，
/// 它若离内容原点有一段边距，整段对话就被横着推出那一段。
/// 不用 `contentMargins(…, for: .scrollContent)`：同一棵树里几块滚动区在同一次更新里定内容边距时，SwiftUI 会把一块的边距写到另一块上、之后不改回（这里犯过：Cue 页另一块滚动区的边被写到对话上，整段左移、上移 16）。
/// `.scrollView` 坐标空间两种边一样不含，对话里按它量的（`CueEndProbe`）不变。
/// Mac 上不画系统滚动条，来回靠右下角的两步（`ChatSteps`）：按"显示滚动条"的系统设置，它要么是常驻的一根粗灰条，
/// 要么是悬浮的、栏露出时亮一下再在主线程逐帧淡掉（约 250ms、千万条指令，每露出一次一回）。手机上的滚动指示条细、只在滚时出现，照系统。
struct ChatScroll<Content: View>: View {
    let readingWidth: CGFloat
    let inset: CGFloat
    let follow: Binding<ChatFollow>
    let holding: Bool
    let below: Beyond?
    let reading: ChatReading
    /// 从哪条看起：它的头一行最多走到顶上（`ChatFollow`）
    let start: UUID?
    @ViewBuilder let content: Content
    @Environment(\.chatBottomInset) var bottomInset
    @Environment(\.replyHeight) private var replyHeight
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.legibilityWeight) private var typeWeight
    @Environment(\.chatLooked) var looked
    @State var anchor = ChatAnchor()
    @State var onScreen: Set<UUID> = []
    @State var offset = ChatOffset()
    @State var held: Held?
    @State var sliding: Task<Void, Never>?
    @State var lift = ContentLift()

    var body: some View {
        GeometryReader { proxy in
            ScrollViewReader { reader in
                let screen = max(0, proxy.size.height - 2 * ChatLayout.edge), padding = bottomPadding(screen.rounded()), keeping = !pinned, start = follow.wrappedValue.start(start)
                ScrollView {
                    // 满一屏多高按外面量到的：键盘收放时它和回复框在同一次带动画的更新里变。
                    // 问滚动区自己（`containerRelativeFrame`）晚一步、不带动画，键盘一收整段当场掉到底，回复框还在半路。
                    // 里面显式竖排正文与末尾锚点：宿主的隐式布局可能把零高锚点放在正文中部。
                    ChatFill(screen: screen) { VStack(spacing: 0) {
                        content.padding(.bottom, padding).background { ContentLift.Anchor(lift: lift, sticks: follow.wrappedValue.following && !follow.wrappedValue.deferred && start == nil).transaction { [anchor] in anchor.eases($0.animation != nil) } }
                            .background { if let below { PullPast(edge: .bottom, pulled: below.pulled) } }
                            .coordinateSpace(.named(chatContentSpace))
                            .environment(\.chatAnchor, anchor)
                            .environment(\.chatLift, lift)
                            .environment(\.chatOnScreen, onScreen)
                            .onGeometryChange(for: ChatOffset.Reading.self) { [offset, anchor, typeSize, typeWeight] proxy in
                                let seen = proxy.bounds(of: .scrollView) ?? .zero, wrap = ChatOffset.Wrap(width: seen.width.rounded(), size: typeSize, weight: typeWeight)
                                return offset.reading(seen, of: proxy.size.height, floating: padding, wrap: wrap, anchor: anchor, keeping: keeping, start: start)
                            } action: { take($0, reader) }
                        Color.clear.frame(height: 0).id(Self.end)
                    } }
                }
                    .defaultScrollAnchor(.bottom, for: .initialOffset)
                    .defaultScrollAnchor(pinned && start == nil ? .bottom : nil, for: .sizeChanges)
                    .environment(\.readingColumnBleeds, proxy.size.width <= readingWidth)
                    .safeAreaPadding(.horizontal, margin(proxy.size.width))
                    .safeAreaPadding(.vertical, ChatLayout.edge)
                    #if os(macOS)
                    .scrollIndicators(.hidden)
                    #else
                    .contentMargins(.horizontal, -margin(proxy.size.width), for: .scrollIndicators)
                    .contentMargins(.top, -ChatLayout.edge, for: .scrollIndicators)
                    .contentMargins(.bottom, replyHeight - ChatLayout.edge, for: .scrollIndicators)
                    #endif
                    .onScrollPhaseChange { _, phase in
                        // 带动画的滚动只有系统的（点状态栏回顶、旁白翻页），也是他要滚的。惯性不算他又动了手：走着时上面补排一段，系统会"停、惯性"来回报好几遍
                        if phase == .interacting || phase == .animating {
                            follow.wrappedValue.steer(past: self.start)
                            lift.halt()
                        } else if follow.wrappedValue.scrolling != (phase == .decelerating) {
                            follow.wrappedValue.scrolling.toggle()
                        }
                    }
                    .onAppear { lift.grabbed = { [follow, start = self.start] holds in if holds { follow.wrappedValue.steer(past: start) } else { follow.wrappedValue.scrolling = false } } }
                    // 还在滚就撤掉了（甩着翻时离开，会话页趁不在眼前整段重摆）：停下的那一下不再报来
                    .onDisappear { if follow.wrappedValue.scrolling { follow.wrappedValue.scrolling = false } }
                    .onChange(of: follow.wrappedValue.scrolling) { catchUp() }
                    #if os(iOS)
                    // 可见区带着动画变高变矮（顶上滑出一条）、内容刚好比一屏多一点时，系统贴底贴到收尾那几帧会松手，差几点又都算贴着，没有读数报来
                    .onChange(of: proxy.size.height) { settle(reader, after: Motion.Glide.duration) }
                    #endif
                    .onChange(of: holding) {
                        let slides = follow.wrappedValue.holdingChanged(holding, sliding: sliding != nil)
                        if holding, let sliding {
                            sliding.cancel()
                            self.sliding = nil
                        }
                        if slides { slide() } else { catchUp() }
                    }
                    .onChange(of: follow.wrappedValue.toNewest) { _, request in if let request { toNewest(request, reader) } }
                    .onChange(of: looked) { if !looked { follow.wrappedValue.leave() } }
                    .onChange(of: [looked, holding, follow.wrappedValue.arrival == .owed], initial: true) {
                        guard looked else { return }
                        // 藏着时系统不排这一页：等走开期间来的排完这一帧，再认停没停好
                        Task {
                            await NextFrame.wait()
                            land()
                        }
                    }
                    // 等的时候上面多排开的几段由正在读的那一条补着，画面不动
                    .onChange(of: follow.wrappedValue.target) { _, target in
                        guard let target else { return }
                        Task {
                            await settled()
                            // 头一次刷新可能赶在这次更新排版之前（`NextFrame`）：要去的那一段还没换成真的
                            if anchor.spot(of: target) == nil { await NextFrame.wait() }
                            // 等的时候又跳去了别处、回了最新处：这一下作废，不然把人拉回上一次要去的地方
                            guard follow.wrappedValue.target == target else { return }
                            go(to: target)
                            await NextFrame.drawn()
                            follow.wrappedValue.arrived(at: target, atNewest: offset.near)
                        }
                    }
                    #if os(iOS)
                    .passageBar(bottom: replyHeight)
                    #endif
            }
        }
    }
}

nonisolated let chatContentSpace = "ChatScroll.content"
