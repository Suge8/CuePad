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
/// 栏的边距只能是滚动区自己的边（`safeAreaPadding`），不能是内容外面的 padding 或居中的框：按条跳（`scrollTo`）时滚动区把那一条对回可见区，
/// 行若离内容原点有一段边距，整段对话就被横着推出那一段。
/// 不用 `contentMargins(…, for: .scrollContent)`：同一棵树里几块滚动区在同一次更新里定内容边距时，SwiftUI 会把一块的边距写到另一块上、之后不改回（这里犯过：Cue 页另一块滚动区的边被写到对话上，整段左移、上移 16）。
/// `.scrollView` 坐标空间两种边一样不含，对话里按它量的（`CueEndProbe`）不变。
/// Mac 上不画系统滚动条，来回靠右下角的两步（`ChatSteps`）：按"显示滚动条"的系统设置，它要么是常驻的一根粗灰条，
/// 要么是悬浮的、栏露出时亮一下再在主线程逐帧淡掉（约 250ms、千万条指令，每露出一次一回）。手机上的滚动指示条细、只在滚时出现，照系统。
struct ChatScroll<Content: View, Key: Equatable>: View {
    let followKey: Key
    let readingWidth: CGFloat
    let inset: CGFloat
    let follow: Binding<ChatFollow>
    let holding: Bool
    let below: (() -> Void)?
    let reading: ChatReading
    private let content: Content
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.chatBottomInset) var bottomInset
    @Environment(\.chatCeiling) var ceiling
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.legibilityWeight) private var typeWeight
    @State var anchor = ChatAnchor()
    @State var onScreen: Set<UUID> = []
    @State var offset = ScrollOffset()
    @State var held: CGFloat?
    @State var sliding: Task<Void, Never>?
    @State var lift = ContentLift()

    init(
        followKey: Key, readingWidth: CGFloat, inset: CGFloat, follow: Binding<ChatFollow>, holding: Bool, below: (() -> Void)?, reading: ChatReading,
        @ViewBuilder content: () -> Content
    ) {
        self.followKey = followKey
        self.readingWidth = readingWidth
        self.inset = inset
        self.holding = holding
        self.below = below
        self.reading = reading
        self.follow = follow
        self.content = content()
    }

    var body: some View {
        GeometryReader { proxy in
            ScrollViewReader { reader in
                let padding = bottomPadding
                // 跳去的那一条落下之后也按正在读的补：它附近估高的段（`ChatSegments`）换成真的，上面的高跟着变；只靠读数里重新对准它（`scrollTo`）的话，
                // 那一下与排版同一次更新，Mac 上实测有落在它下面一屏多的
                let keeping = !pinned && !follow.wrappedValue.growsUp && !follow.wrappedValue.flying
                ScrollView {
                    // 显式竖排正文与末尾锚点：宿主的隐式布局可能把零高锚点放在正文中部。
                    ZeroWidthSkip { VStack(spacing: 0) {
                        content.padding(.bottom, padding).background { ContentLift.Anchor(lift: lift) }
                            .coordinateSpace(.named(chatContentSpace))
                            .environment(\.chatAnchor, anchor)
                            .environment(\.chatLift, lift)
                            .environment(\.chatOnScreen, onScreen)
                            .environment(\.chatSeeksAsk, follow.wrappedValue.target?.landing == .ask)
                        Color.clear.frame(height: 0).id(Self.end)
                    } }
                }
                    .defaultScrollAnchor(.bottom, for: .initialOffset)
                    .defaultScrollAnchor(.bottom, for: .alignment)
                    .defaultScrollAnchor(pinned ? .bottom : nil, for: .sizeChanges)
                    .environment(\.readingColumnBleeds, proxy.size.width <= readingWidth)
                    .safeAreaPadding(.horizontal, margin(proxy.size.width))
                    .safeAreaPadding(.vertical, ChatLayout.edge)
                    #if os(macOS)
                    .scrollIndicators(.hidden)
                    #else
                    .contentMargins(.horizontal, -margin(proxy.size.width), for: .scrollIndicators)
                    .contentMargins(.top, -ChatLayout.edge, for: .scrollIndicators)
                    .contentMargins(.bottom, bottomInset - ChatLayout.edge, for: .scrollIndicators)
                    #endif
                    .pulledPast(.bottom, below)
                    .onScrollPhaseChange { _, phase in
                        let scrolling = phase == .interacting || phase == .decelerating
                        if follow.wrappedValue.scrolling != scrolling { follow.wrappedValue.scrolling = scrolling }
                    }
                    // 手指还按着就撤掉了（Cue 页拉过头换到另一面）：停下的那一下不再报来
                    .onDisappear { if follow.wrappedValue.scrolling { follow.wrappedValue.scrolling = false } }
                    .onScrollGeometryChange(for: Reading.self) { geometry in
                        // 可见区底边 = 偏移 + 顶部 inset + 容器高（containerSize 已扣掉上下 inset）
                        let read = geometry.contentOffset.y + geometry.contentInsets.top
                        let screen = geometry.containerSize.height.rounded()
                        offset.set(read: max(0, read.rounded()), end: (geometry.contentSize.height - geometry.containerSize.height).rounded(), container: screen, wrap: Wrap(width: geometry.containerSize.width.rounded(), size: typeSize, weight: typeWeight))
                        let tracked = anchor.track(read: read, height: geometry.containerSize.height, keeping: keeping)
                        let settled = read + tracked.shift
                        let distance = max(0, (geometry.contentSize.height - settled - geometry.containerSize.height).rounded())
                        return Reading(
                            nearNewest: distance <= ChatFollow.slack, nearOldest: settled < screen,
                            height: (geometry.contentSize.height - padding).rounded(), floating: padding, anchor: tracked,
                            sideways: (geometry.contentOffset.x + geometry.contentInsets.leading).rounded())
                    } action: { previous, reading in
                        #if os(iOS)
                        if reading.sideways != 0 { lift.level(by: reading.sideways) }
                        #endif
                        let delivered = offset.deliver(reading)
                        let last = delivered.reading ?? previous
                        // 钮在底边的折叠在开合（`RisingFold`）：这一段的高不是在末尾长出来的，它底下的留在原处，不滑、不留白。
                        // 贴着最新时底边锚定已经做到；没贴着时系统的底边锚定不管，每帧把偏移跟上变的那一截
                        let unfolding = follow.wrappedValue.growsUp, taller = reading.height - last.height
                        if unfolding, !pinned, taller != 0 { lift.scroll(by: taller) }
                        let glides = delivered.reading != nil && !delivered.rewrapped
                        if reading.anchor.onScreen != onScreen { onScreen = reading.anchor.onScreen }
                        if self.reading.above != reading.anchor.above { self.reading.above = reading.anchor.above }
                        let (moved, follows) = anchor.take()
                        if follows, moved != 0 { lift.scroll(by: moved) }
                        if follow.wrappedValue.prepending, taller > 0 {
                            // 上面排开的一批到了。离最早那头还近不近当场定，再排哪一批不看之后的读数来得早晚：没贴着最新时按跟过正在读的那一条之后的位置
                            // （读数已按它算）；贴着最新时正在读的就是最新处，停回新的最新处（打开时顶栏边距刚生效、系统把偏移放回了顶上，读数也不在最新处）
                            if follow.wrappedValue.atNewest, !follow.wrappedValue.scrolling {
                                toEnd(reader)
                                settle(reader, animated: false)
                                follow.wrappedValue.prepended(nearOldest: offset.end < offset.container)
                                return
                            }
                            follow.wrappedValue.prepended(nearOldest: reading.nearOldest)
                        }
                        if !unfolding, taller != 0, !follow.wrappedValue.scrolling, let target = follow.wrappedValue.target {
                            reader.go(to: target)
                            return
                        }
                        // 滑多少、留多少只算正在读的往下长出、收走的。上面的（图晚一步显出来、离屏空白换成真的）眼前没动过：
                        // 按总高算的话，上面矮了多少就在底下垫多高的空白，矮得多时整栏被顶出屏幕。两个数各自取整，差一点不算
                        let tail = taller - moved, grown = unfolding || abs(tail) <= 1 ? 0 : tail
                        let rising = fill(grown)
                        let following = follow.wrappedValue.atNewest && !follow.wrappedValue.scrolling
                        var next = follow.wrappedValue
                        // 算用户滚走的只有偏移真的挪了的那次：手指按着、甩着的期间可见区变高矮（键盘、输入框随贴底状态收起与展开）、内容边距变了，
                        // 离最新处也会越线，那不是用户滚的。算进去的话贴底状态改了回复框，回复框又改回可见区，一次排版里来回翻、永不收敛，主线程卡死
                        next.scrolled(
                            atNewest: reading.nearNewest || following, nearOldest: reading.nearOldest,
                            byUser: next.scrolling && delivered.moved)
                        let defers = following && grown > 0 && next.deferGrowth(holding: holding)
                        if next != follow.wrappedValue { follow.wrappedValue = next }
                        guard following, !defers else { return }
                        // 新内容、正在说的话在下面长出来：底锚已在同一次排版里停到新的最新处（`pinned`），不再滑。
                        // 贴着最新却离最新处远了（系统挪的：栏的高度第一次加进内容边距时它把偏移放回顶上）、回复框长高了：直接补滚过去。在读数里补（布局定下来之后）。
                        // 回复框长高不等离远了才补：Mac 打开会话时回复框比占位高，读数已报在底、画面与点按却还停在原处，最后一行压在回复框下、选不中；
                        // 内容或浮着的那块变矮（回复框上的问题卡答掉后让出的高一下收起、一格收起）、偏移已越过最新处时也补回去：iOS 的滚动区不一定自己退回来，
                        // 底下空着一截，矮得多时整屏空白。只认变矮：发出一句的那一拍里有一次读数的可见区还没算上两行的输入框，
                        // 按"越过了"补回的话对话先掉下去再滑上来
                        let shrank = taller < 0 || reading.floating < last.floating
                        if grown < 0, glides, reading.nearNewest, offset.read <= max(offset.end, 0) { keep(-grown) }
                        if !Self.followsKeyboard, delivered.viewShrank, !next.deferred {
                            // 窗口变矮（Mac）：读数报已停在新的最新处，画面却隔一次就有一次还在原处（实测 27.3），最后几行压在回复框下
                            toEnd(reader)
                            settle(reader)
                        } else if grown > 0, reading.nearNewest {
                            if glides, rising > 0 { rise(by: rising) }
                        } else if Self.followsKeyboard, delivered.viewShrank, grown == 0 {
                            // 可见区从底下变矮、内容没变：键盘升起来了（系统先把它算进内容边距，键盘才开始升）。整段滑上去，
                            // 对话与键盘、回复框一起走；当下补滚的话整段对话先一下跳到终点，键盘与回复框还在半路
                            slide(reader)
                        } else if (!reading.nearNewest && !next.deferred) || reading.floating > last.floating || (shrank && offset.read > offset.end) {
                            toEnd(reader)
                            settle(reader)
                        }
                    }
                    .onChange(of: holding) {
                        let slides = follow.wrappedValue.holdingChanged(holding, sliding: sliding != nil)
                        if holding, let sliding {
                            sliding.cancel()
                            self.sliding = nil
                        }
                        if slides { slide(reader) }
                    }
                    .onChange(of: follow.wrappedValue.toNewest) { _, request in if let request { toNewest(sent: request.sent, reader) } }
                    // 跳到某一条：按条的 id 在整段内容里找（`ScrollViewReader`；滚动位置的按 id 跳只认滚动目标布局的直接子视图，条在段里）。
                    // 等这一下顶栏让开、回复框收起排好了再滚：同一次更新里滚，滚动区不动
                    .onChange(of: follow.wrappedValue.target) { _, target in
                        guard let target else { return }
                        Task {
                            await NextFrame.wait()
                            // 等的这一帧里又跳去了别处、回了最新处：这一下作废，不然把人拉回上一次要去的地方
                            guard follow.wrappedValue.target == target else { return }
                            reader.go(to: target)
                            await NextFrame.drawn()
                            follow.wrappedValue.arrived(at: target, atNewest: offset.end - offset.read <= ChatFollow.slack)
                        }
                    }
                    #if os(iOS)
                    .passageBar(bottom: bottomInset)
                    #endif
                    .scrollCeiling(ceiling, inset: proxy.safeAreaInsets.top)
            }
        }
    }
}

private extension ScrollViewProxy {
    func go(to target: ChatFollow.Target) {
        if target.landing == .ask { scrollTo(AskSpot.id, anchor: target.anchor) } else { scrollTo(target.id, anchor: target.anchor) }
    }
}

nonisolated let chatContentSpace = "ChatScroll.content"

/// 宽为 0 的提议不排对话。滚动区的边是它自己的安全区（`safeAreaPadding`），系统排这几层边时先问滚动区按 0 宽的最小尺寸，
/// 滚动区就把整段对话按 0 宽排一遍——一字一行，比按真宽排贵好几倍——连带里面几块按几个中间宽再排；之后才按真宽排。
/// 打开一个长会话时这些没人看的排版占了文字排版的七成（真实库，看板→会话：同一段回答按 0、122、632 各排一次，0 宽那次 94M、真宽 18M）。
/// 0 宽只出自这种最小尺寸的问法：页不会把对话真摆成 0 宽，答 0 对边的排法没有影响（几层边都是固定的边距，不放内容）。
private struct ZeroWidthSkip: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard proposal.width != 0, let child = subviews.first else { return .zero }
        return child.sizeThatFits(proposal)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: proposal)
    }
}
