import SwiftUI

/// 对话的滚动区（会话页与 Cue 页，各端共用，经 `ChatColumn`）。停在哪由 `ChatFollow` 定。
/// 本机正在和 iCloud 对（`holding`，回到前台、刚打开时拉到的积压一页页地到）时，贴着最新也先不跟：新的长在可见区下面、看着的不动，
/// 对完再一次滑上来——一页一滑的话整段对话一路往下闪。自己发出一句、点"回到最新"照常立刻去。
///
/// 对话不用懒加载栈、只排最近几条（`Conversation` 的窗口）：懒加载栈的总高与偏移都是按估计高度推出来的，回答高矮悬殊时
/// 贴底会落在内容外、整页空白（WWDC26「Dive into lazy stacks」也说绝对偏移不可靠）；整段排开位置是确定的。
/// 没贴着最新时，正在读的那一条在内容里挪了（往上翻快到头时上面再排开一段、空白段换成真的、改宽重排）就当场把可见区跟过去，
/// 正在读的不动（`ChatAnchor`、`ContentLift.scroll`）。
///
/// 滚动位置只归 `ContentLift` 放，不满一屏时整段贴着底也是自己排满一屏（见 `body`）。系统的锚定（`defaultScrollAnchor`，三种都是）和按编号滚（`scrollTo`）一样都不用：
/// 它们到下一次更新才生效，和当场放的抢着放，谁后到听谁的。那样每处都得再核对、再补滚一次，补的几处又互相依赖，拆掉哪处都看不出它在兜什么。
///
/// 栏的边距是滚动区自己的边（`safeAreaPadding`）：露着的那一片（`.scrollView` 坐标空间）不含它。
/// 不用 `contentMargins(…, for: .scrollContent)`：同一棵树里几块滚动区在同一次更新里定内容边距时，SwiftUI 会把一块的边距写到另一块上、之后不改回（这里犯过：Cue 页另一块滚动区的边被写到对话上，整段左移、上移 16）。
/// Mac 上不画系统滚动条，来回靠右下角的两步（`ChatSteps`）：按"显示滚动条"的系统设置，它要么是常驻的一根粗灰条，
/// 要么是悬浮的、栏露出时亮一下再在主线程逐帧淡掉（约 250ms、千万条指令，每露出一次一回）。手机上的滚动指示条细、只在滚时出现，照系统。
struct ChatScroll<Content: View>: View {
    let readingWidth: CGFloat
    let inset: CGFloat
    let follow: Binding<ChatFollow>
    let holding: Bool
    let below: Beyond?
    let lift: ContentLift
    /// 从哪条看起：它的头一行最多走到顶上（`ChatFollow`）
    let start: UUID?
    @ViewBuilder let content: Content
    @Environment(\.replySeat) private var seat
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.legibilityWeight) private var typeWeight
    @Environment(\.chatLook) private var look

    var bottomInset: CGFloat { seat.open }
    var looked: Bool { look.on }

    var body: some View {
        GeometryReader { proxy in
            let screen = max(0, proxy.size.height - 2 * ChatLayout.edge), keeping = !follow.wrappedValue.pinned
            let start = follow.wrappedValue.start(start), share = follow.wrappedValue.share(of: start)
            ScrollView {
                // 满一屏多高按外面量到的：键盘收放时它和回复框在同一次带动画的更新里变。
                // 问滚动区自己（`containerRelativeFrame`）晚一步、不带动画，键盘一收整段当场掉到底，回复框还在半路。
                ChatFill(screen: screen) {
                    content.modifier(BottomRoom(screen: screen.rounded(), floor: lift.floor) { [offset, anchor, typeSize, typeWeight] proxy, room in
                        let seen = proxy.bounds(of: .scrollView) ?? .zero, wrap = ChatOffset.Wrap(width: seen.width.rounded(), size: typeSize, weight: typeWeight)
                        return offset.reading(
                            seen, of: proxy.size.height, floating: room.padding, inset: room.inset, room: room.drops, wrap: wrap, anchor: anchor, keeping: keeping, start: start, share: share)
                    } changed: {
                        take()
                    })
                    .background { ContentLift.Anchor(lift: lift).transaction { [anchor] in anchor.eases($0.animation != nil) } }
                    .background { if let below { PullPast(edge: .bottom, pulled: below.pulled) } }
                    .coordinateSpace(.named(chatContentSpace))
                }
            }
                #if os(iOS)
                .background { ContentLift.Backing(lift: lift).ignoresSafeArea() }
                #endif
                .modifier(HeldAtOnce(floor: lift.floor))
                .environment(\.chatAnchor, anchor)
                .environment(\.chatLift, lift)
                .environment(\.readingColumnBleeds, proxy.size.width <= readingWidth)
                .safeAreaPadding(.horizontal, margin(proxy.size.width))
                .safeAreaPadding(.vertical, ChatLayout.edge)
                #if os(macOS)
                .scrollIndicators(.hidden)
                #else
                .contentMargins(.horizontal, -margin(proxy.size.width), for: .scrollIndicators)
                .contentMargins(.top, -ChatLayout.edge, for: .scrollIndicators)
                // 不跟水滴、也不跟收起的回复框：这一道边经环境往下传，它一变里面每段字都醒来核对一遍
                .contentMargins(.bottom, seat.open(shown: false) - ChatLayout.edge, for: .scrollIndicators)
                #endif
                .onScrollPhaseChange { was, phase in
                    // 带动画的滚动只有系统的（点状态栏回顶、旁白翻页），也是他要滚的
                    if phase == .interacting || phase == .animating {
                        lift.grab(leaves: phase == .animating)
                    } else if phase == .idle, was != .idle {
                        lift.catchUp()
                    }
                }
                .onChange(of: self.start, initial: true) {
                    // 从哪条看起、还跟不跟都当场改，不等下一次排版：滚起来的头一下常和它同一拍到，照之前的认就是还停在那条的头一行上，松手被带到最底
                    lift.taken = { [follow, offset, anchor, reading = lift.reading, start = self.start] in
                        var next = follow.wrappedValue
                        next.steer(past: start, away: reading.away, leaves: $0)
                        follow.wrappedValue = next
                        offset.pass()
                        if !next.pinned { anchor.keeps() }
                    }
                }
                .onChange(of: holding) { follow.wrappedValue.holdingChanged(holding) }
                // 对话还没挂上就要去的（对 Cue 说第一句时还是欢迎语）也接：没人接的话它一直挂着，之后来的都不跟
                .onChange(of: follow.wrappedValue.toNewest, initial: true) { _, request in if let request { toNewest(request) } }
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
                .onChange(of: follow.wrappedValue.target, initial: true) { _, target in
                    guard let target else { return }
                    Task {
                        await settled()
                        // 等的时候又跳去了别处、回了最新处：这一下作废，不然把人拉回上一次要去的地方
                        guard follow.wrappedValue.target == target else { return }
                        go(to: target)
                        await NextFrame.drawn()
                        follow.wrappedValue.arrived(at: target, atNewest: offset.near)
                    }
                }
                #if os(iOS)
                .passageBar()
                #endif
        }
    }
}

/// 对话底下留着的空白（`ChatScroll+Scrolling.swift`）
@Observable final class ChatFloor {
    struct Held {
        var height: CGFloat
        /// 留下时回复框让出多高、对话露着多高。刚发出的（`sent`）留的正是回复框要收起的那截，不从里面扣
        var inset: CGFloat
        var screen: CGFloat

        func left(over inset: CGFloat, in screen: CGFloat) -> CGFloat { height - max(0, self.inset - inset) - max(0, self.screen - screen) }
    }

    var held: Held?

    /// 回复框让出 `inset`、对话露着 `screen` 时，底下一共空多高
    func padding(over inset: CGFloat, in screen: CGFloat) -> CGFloat { max(inset, held?.left(over: inset, in: screen) ?? 0) }
}

/// 对话底下空多高，只有这一层跟着变：写在滚动区身上的话，水滴一来一去滚动区整个重算，里面每段字都醒来核对一遍，落下那一刻多忙四毫秒。
private struct BottomRoom: ViewModifier {
    struct Room {
        let padding: CGFloat, inset: CGFloat, drops: CGFloat
    }

    let screen: CGFloat
    let floor: ChatFloor
    let read: @Sendable (GeometryProxy, Room) -> ChatOffset.Reading
    let changed: () -> Void
    @Environment(\.replySeat) private var seat

    func body(content: Content) -> some View {
        let inset = seat.open, room = Room(padding: floor.padding(over: inset, in: screen), inset: inset, drops: seat.drops)
        content.padding(.bottom, room.padding)
            .onGeometryChange(for: ChatOffset.Reading.self) { [read] in read($0, room) } action: { _ in changed() }
    }
}

/// 空白当场留、当场填：同一次更新里外面正起着动画（气泡落下）时，滚动区的高会被一起带着变，整段先窜上去再落回来
private struct HeldAtOnce: ViewModifier {
    let floor: ChatFloor

    func body(content: Content) -> some View { content.animation(nil, value: floor.held?.height) }
}

nonisolated let chatContentSpace = "ChatScroll.content"
