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
/// 栏的边距只能是滚动区自己的边（`safeAreaPadding`），不能是内容外面的 padding 或居中的框：滚到末尾（`toEnd`）时滚动区把末尾那一行对回可见区，
/// 它若离内容原点有一段边距，整段对话就被横着推出那一段。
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
    let below: Beyond?
    let reading: ChatReading
    @ViewBuilder let content: Content
    @Environment(\.chatBottomInset) var bottomInset
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.legibilityWeight) private var typeWeight
    @State var anchor = ChatAnchor()
    @State var onScreen: Set<UUID> = []
    @State var offset = ScrollOffset()
    @State var held: CGFloat?
    @State var sliding: Task<Void, Never>?
    @State var lift = ContentLift()

    var body: some View {
        GeometryReader { proxy in
            ScrollViewReader { reader in
                let padding = bottomPadding
                let keeping = !pinned && !follow.wrappedValue.growsUp
                ScrollView {
                    // 显式竖排正文与末尾锚点：宿主的隐式布局可能把零高锚点放在正文中部。
                    ZeroWidthSkip { VStack(spacing: 0) {
                        content.padding(.bottom, padding).background { ContentLift.Anchor(lift: lift).transaction { [anchor] in anchor.eases($0.animation != nil) } }
                            .background { if let below { PullPast(edge: .bottom, pulled: below.pulled) } }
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
                    .onScrollPhaseChange { _, phase in
                        // 带动画的滚动只有系统的（点状态栏回顶、旁白翻页），也是他要滚的。惯性不算他又动了手：走着时上面补排一段，系统会"停、惯性"来回报好几遍
                        if phase == .interacting || phase == .animating {
                            follow.wrappedValue.steer()
                            lift.halt()
                        } else if follow.wrappedValue.scrolling != (phase == .decelerating) {
                            follow.wrappedValue.scrolling.toggle()
                        }
                    }
                    .onAppear { lift.grabbed = { [follow] holds in if holds { follow.wrappedValue.steer() } else { follow.wrappedValue.scrolling = false } } }
                    // 还在滚就撤掉了（甩着翻时离开，会话页趁不在眼前整段重摆）：停下的那一下不再报来
                    .onDisappear { if follow.wrappedValue.scrolling { follow.wrappedValue.scrolling = false } }
                    .onScrollGeometryChange(for: Reading.self) { geometry in
                        // 可见区底边 = 偏移 + 顶部 inset + 容器高（containerSize 已扣掉上下 inset）
                        let read = geometry.contentOffset.y + geometry.contentInsets.top
                        let screen = geometry.containerSize.height.rounded()
                        let tracked = anchor.track(read: read, height: geometry.containerSize.height, keeping: keeping)
                        let settled = read + tracked.shift
                        offset.set(
                            newest: geometry.contentSize.height - geometry.containerSize.height - geometry.contentInsets.top, read: max(0, read.rounded()),
                            end: (geometry.contentSize.height - geometry.containerSize.height).rounded(),
                            near: (geometry.contentSize.height - settled - geometry.containerSize.height).rounded() <= ChatFollow.slack,
                            container: screen, wrap: Wrap(width: geometry.containerSize.width.rounded(), size: typeSize, weight: typeWeight))
                        return Reading(
                            nearNewest: offset.near, nearOldest: settled < screen,
                            height: (geometry.contentSize.height - padding).rounded(), floating: padding, anchor: tracked,
                            sideways: (geometry.contentOffset.x + geometry.contentInsets.leading).rounded())
                    } action: { previous, reading in
                        #if os(iOS)
                        if reading.sideways != 0 { lift.level(by: reading.sideways) }
                        #endif
                        let delivered = offset.deliver(reading)
                        // 打开时停在底部是系统按 `initialOffset` 放的。没经它滚过它就一直当作刚打开，内容每长一次再放一次：在上面看着的、先不跟的都被拽到底。头一次读数就经它滚一下，之后都归这里
                        if delivered.reading == nil { toEnd(reader) }
                        let last = delivered.reading ?? previous
                        // 钮在底边的折叠在开合（`RisingFold`）：这一段的高不是在末尾长出来的，它底下的留在原处，不滑、不留白。
                        // 贴着最新时底边锚定已经做到；没贴着时系统的底边锚定不管，每帧把偏移跟上变的那一截
                        let unfolding = follow.wrappedValue.growsUp, taller = reading.height - last.height
                        if unfolding, !pinned, taller != 0 { lift.scroll(by: taller) }
                        let glides = delivered.reading != nil && !delivered.rewrapped
                        // 正滑过去时出发的那一处还露着，不换成空白
                        let onScreen = lift.travels ? self.onScreen.union(reading.anchor.onScreen) : reading.anchor.onScreen
                        if onScreen != self.onScreen { self.onScreen = onScreen }
                        if self.reading.above != reading.anchor.above { self.reading.above = reading.anchor.above }
                        let (moved, follows) = anchor.take()
                        if follows, moved != 0 { lift.scroll(by: moved) }
                        if follow.wrappedValue.prepending, taller > 0 {
                            // 上面排开的一批到了。离最早那头还近不近当场定，再排哪一批不看之后的读数来得早晚：没贴着最新时按跟过正在读的那一条之后的位置
                            // （读数已按它算）；贴着最新时正在读的就是最新处，停回新的最新处（打开时顶栏边距刚生效、系统把偏移放回了顶上，读数也不在最新处）
                            if follow.wrappedValue.following {
                                toEnd(reader)
                                settle(reader, animated: false)
                                follow.wrappedValue.prepended(nearOldest: offset.end < offset.container)
                                return
                            }
                            follow.wrappedValue.prepended(nearOldest: reading.nearOldest)
                        }
                        // 滑多少、留多少只算正在读的往下长出、收走的。上面的（图晚一步显出来、离屏空白换成真的）眼前没动过：
                        // 按总高算的话，上面矮了多少就在底下垫多高的空白，矮得多时整栏被顶出屏幕。两个数各自取整，差一点不算
                        let tail = taller - moved, grown = unfolding || abs(tail) <= 1 ? 0 : tail
                        // 滚起来的头一下，"他在滚"（`onScrollPhaseChange`）排在这次读数后面才报。只等它的话这一下先被当成系统挪走的、拽回最新处：
                        // 滚轮拨得快、甩得急时一下就越过 `slack`，下下都被拽回来，往上怎么都滚不动
                        let scrolling = follow.wrappedValue.scrolling || lift.scrolled, following = follow.wrappedValue.following && !scrolling
                        // 带着动画变的（点开一块、细节晚到、收起）系统一帧帧挪，这里不滑。它挪完之前（滚动视图的内容高还没到上一次读数的高）位置都归它
                        let eased = anchor.eased && taller != 0, easing = offset.easing && abs(lift.height - last.height - last.floating) > 1
                        offset.easing = eased || easing
                        // 这期间不动留白：一下就扣掉、添上，高却还在慢慢变，整段先跳一截再回来，iPhone 上还会把它停在半路
                        let rising = eased || easing ? grown : fill(grown)
                        var next = follow.wrappedValue
                        // 算用户滚走的只有偏移真的挪了的那次：手指按着、甩着的期间可见区变高矮（键盘、输入框随贴底状态收起与展开）、内容边距变了，
                        // 离最新处也会越线，那不是用户滚的。算进去的话贴底状态改了回复框，回复框又改回可见区，一次排版里来回翻、永不收敛，主线程卡死
                        next.scrolled(
                            atNewest: reading.nearNewest || following, nearOldest: reading.nearOldest,
                            byUser: scrolling && delivered.moved)
                        let defers = following && grown > 0 && next.deferGrowth(holding: holding)
                        if next != follow.wrappedValue { follow.wrappedValue = next }
                        if eased { return }
                        guard following, !defers else {
                            // 没在跟着：不满一屏时整段贴着底，末尾长多少系统就往上挪多少，到顶上不空为止，剩下的长在底下；
                            // 底下收走的，画面越过新的底多少就留多少空白——它还在挪时，此刻的底可能比挪完的低，按越过得多的那个
                            let past = min(-grown, max(offset.read - offset.end, -grown - lift.room))
                            if glides, grown > 0, !delivered.filled { lift.slide(by: min(rising, -delivered.end)) }
                            if glides, past > 0 { keep(past) }
                            return
                        }
                        // 新内容、正在说的话在下面长出来：跟到新的最新处，整段滑上去。
                        // 贴着最新却离最新处远了（系统挪的：栏的高度第一次加进内容边距时它把偏移放回顶上）、回复框长高了：直接补滚过去。在读数里补（布局定下来之后）。
                        // 回复框长高不等离远了才补：Mac 打开会话时回复框比占位高，读数已报在底、画面与点按却还停在原处，最后一行压在回复框下、选不中；
                        // 内容或浮着的那块变矮（回复框上的问题卡答掉后让出的高一下收起、一格收起）、偏移已越过最新处时也补回去：iOS 的滚动区不一定自己退回来，
                        // 底下空着一截，矮得多时整屏空白。只认变矮：发出一句的那一拍里有一次读数的可见区还没算上两行的输入框，
                        // 按"越过了"补回的话对话先掉下去再滑上来
                        let shrank = taller < 0 || reading.floating < last.floating
                        if grown < 0, glides, !easing, reading.nearNewest, offset.read <= max(offset.end, 0) { keep(-grown) }
                        if !Self.followsKeyboard, delivered.viewShrank, !next.deferred {
                            // 窗口变矮（Mac）：读数报已停在新的最新处，画面却隔一次就有一次还在原处（实测 27.3），最后几行压在回复框下
                            toEnd(reader)
                            settle(reader)
                        } else if easing || grown > 0 && !delivered.filled {
                            // 位置归系统放，这里只滑：它还在挪；或原来不满一屏——它撤掉短内容贴底的那段边距时连偏移一起挪，放得准，这里再放就挪了两遍，滚过了底。
                            // 收走的先扣此刻离底还有的那截（`room`），扣不够的才会掉下来
                            if glides { lift.slide(by: grown > 0 ? rising : min(0, grown + lift.room)) }
                        } else if grown > 0 || grown == 0 && moved != 0, reading.nearNewest || offset.end - offset.read <= grown + ChatFollow.slack {
                            // 填进留白的那一截，底下跟着收掉同样高
                            lift.follow(to: offset.newest - (grown - rising), above: moved, glides: glides)
                        } else if Self.followsKeyboard, delivered.viewShrank, grown == 0 {
                            // 可见区从底下变矮、内容没变：键盘升起来了（系统先把它算进内容边距，键盘才开始升）。整段滑上去，
                            // 对话与键盘、回复框一起走；当下补滚的话整段对话先一下跳到终点，键盘与回复框还在半路
                            slide()
                        } else if (!reading.nearNewest && !next.deferred) || reading.floating > last.floating || (shrank && offset.read > offset.end) {
                            toEnd(reader)
                            settle(reader)
                        }
                    }
                    .onChange(of: follow.wrappedValue.scrolling) { catchUp() }
                    .onChange(of: holding) {
                        let slides = follow.wrappedValue.holdingChanged(holding, sliding: sliding != nil)
                        if holding, let sliding {
                            sliding.cancel()
                            self.sliding = nil
                        }
                        if slides { slide() } else { catchUp() }
                    }
                    .onChange(of: follow.wrappedValue.toNewest) { _, request in if let request { toNewest(request.cause, reader) } }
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
                    .passageBar(bottom: bottomInset)
                    #endif
            }
        }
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
