import SwiftUI

extension ChatScroll {
    #if os(iOS)
    static var followsKeyboard: Bool { true }
    #else
    static var followsKeyboard: Bool { false }
    #endif

    func margin(_ width: CGFloat) -> CGFloat { ChatLayout.margin(width, readingWidth: readingWidth, inset: inset) }

    var pinned: Bool { follow.wrappedValue.pinned(holding: holding) }

    /// 贴着最新时对话底下让出的高先留成留白（`held`），接着长出来的先填它，填进去的那一截对话不动，填不下的才上滑；留白不自己收，等下一次长出来。
    /// 让出高的两处：发出时回复框当下收起、发出的话要等写进库才到；一轮做完小人收走、收起一格。跟着变矮的话贴着最新的整段对话先沉下去，
    /// 接着到的那句、长出的回答又把它顶上来；到时自己收的话回答显完后整段再沉一下。代价是短回答之后回复框上方空着一截，直到下一句。
    /// 看内容长高，不看 `followKey`：它还算着别的（之前那句的送达情况），可能比那句先变。
    /// 排在内容里而不是内容边距：Mac 的滚动区改边距要晚一次排版才生效，那时它自己把偏移一下挪到底，就滑不起来了。
    /// 键盘是安全区，不在这里：发出时键盘随即收起，对话跟着键盘的动画走，不留。
    /// 叠在那一块上方的提示不在这里让：它落在对话末尾常驻的那一行的位置上（`ChatLiveSlot`）。
    var bottomPadding: CGFloat { max(bottomInset, held ?? 0) }

    func keep(_ shrunk: CGFloat) { held = bottomPadding + shrunk }

    /// 长出来的先填留白，返回没填下、要滑上去的那一截。
    @discardableResult func fill(_ grown: CGFloat) -> CGFloat {
        guard let held, grown > 0 else { return grown }
        self.held = held - grown > bottomInset ? held - grown : nil
        return grown - min(grown, max(0, held - bottomInset))
    }

    /// 同样的内容折成多少行由这几样定。它们变了，内容变高变矮是整段重新折行，不是末尾长出来或收走了什么：不滑，也不替它留白
    struct Wrap: Equatable {
        var width: CGFloat = 0
        var size = DynamicTypeSize.large
        var weight: LegibilityWeight?
    }

    final class ScrollOffset {
        /// 停在最新处时滚动视图该在哪（`ContentLift.follow`）
        private(set) var newest: CGFloat = 0
        private(set) var read: CGFloat = 0
        private(set) var end: CGFloat = 0
        /// 够不够近，算贴着最新：只在这里判
        private(set) var near = true
        private(set) var container: CGFloat = 0
        /// 带着动画变的那次，系统还在一帧帧挪
        var easing = false
        private var wrap = Wrap()
        /// 不用 action 给的旧值：那是上一次求值，中间几次变化（打开时排开更早的一段）可能求了值却没调 action，拿它比内容变没变高会漏掉。
        private var delivered: (reading: Reading, container: CGFloat, wrap: Wrap, read: CGFloat)?

        struct Delivered {
            let reading: Reading?
            let viewShrank: Bool
            let rewrapped: Bool
            let moved: Bool
            /// 上一次可见区多高；头一次读数时不知道，按不满一屏算
            let container: CGFloat
        }

        func set(newest: CGFloat, read: CGFloat, end: CGFloat, near: Bool, container: CGFloat, wrap: Wrap) {
            (self.newest, self.read, self.end, self.near, self.container, self.wrap) = (newest, read, end, near, container, wrap)
        }

        func deliver(_ reading: Reading) -> Delivered {
            defer { delivered = (reading, container, wrap, read) }
            return Delivered(
                reading: delivered?.reading, viewShrank: delivered.map { container < $0.container } ?? false,
                rewrapped: delivered.map { wrap != $0.wrap } ?? true, moved: delivered.map { $0.read != read } ?? true, container: delivered?.container ?? .infinity)
        }
    }

    /// action 只在读数变了才跑，滚动时每帧不碰页面的状态；所以可见区自己的尺寸与边距（偏移、最新处、可见区的高）只记在 `ScrollOffset`，不进读数：
    /// 推入页面、App 刚打开时系统要排好几遍才定下导航栏的高与短内容贴底的那段边距，一帧里接连变好几次，进了读数 action 在一帧里就跑好几遍，
    /// 系统丢掉第三遍起的（连同最后定下来的那次）。系统挪走了偏移时越线变了照样会来（`nearNewest`）。
    struct Reading: Equatable {
        var nearNewest: Bool
        var nearOldest: Bool
        var height: CGFloat
        var floating: CGFloat
        var anchor: ChatAnchor.Tracked
        /// 可见区横着偏开了多少（对话只竖着滚，应当总是 0）
        var sideways: CGFloat
    }

    /// 要去的地方等这一帧提交了才知道在哪：贴底状态、回复框收放、键盘让出的边、要去的那一段换成真的，都在这一次更新里变。
    /// 甩着翻时点了 ↑ ↓，等惯性走完再走：它报的阶段断断续续，按这一帧里还挪没挪认。他又动手滚了就不去了（`ChatFollow.steer`）。
    func settled() async {
        lift.stopCoasting()
        var coasting = follow.wrappedValue.scrolling
        await NextFrame.wait()
        while coasting, !Task.isCancelled {
            let read = offset.read
            await NextFrame.wait()
            coasting = follow.wrappedValue.scrolling || offset.read != read
        }
    }

    /// 滑到最新处。
    func slide() {
        sliding?.cancel()
        sliding = Task {
            await settled()
            guard !Task.isCancelled else { return }
            sliding = nil
            follow.wrappedValue.departed()
            guard follow.wrappedValue.following else { return }
            lift.travel(to: .infinity, over: anchor)
        }
    }

    /// 他滚着、按着，或正和 iCloud 对的时候，底下长出来的没有跟。都过去了还算跟着最新、画面却不在那里，就滑过去。
    func catchUp() { if pinned, !offset.near { slide() } }

    /// 去某一条。
    func go(to target: ChatFollow.Target) {
        guard let spot = anchor.spot(of: target) else { return }
        lift.travel(to: spot.top + target.share * (spot.height - offset.container), over: anchor, glides: target.flashes)
    }

    /// 补滚到了没有：读数报的最新处比滚动区真用上的内容高早一步（回复框一帧里接连长高两次，第二次补滚按旧的内容高被截在半路），
    /// 下一帧还没到最新处就再滑过去。只补一次，不轮询。`after`：带着动画变的，等它走完再核对。
    /// 在上面排开一段后停回最新处（`prepending`）也会被截在半路（打开时排开的那一段与上一次上滑挤在相邻两帧），那时不带动画：正在读的就是最新处，不该看到一段滑动。
    func settle(_ reader: ScrollViewProxy, animated: Bool = true, after delay: TimeInterval = 0) {
        Task {
            try? await Task.sleep(for: .seconds(delay))
            await NextFrame.wait()
            guard pinned, sliding == nil, offset.read < offset.end else { return }
            if animated { lift.travel(to: .infinity, over: anchor) } else { toEnd(reader) }
        }
    }

    func toNewest(_ cause: ChatFollow.ToNewest.Cause, _ reader: ScrollViewProxy) {
        switch cause {
        case .sent: held = bottomPadding
        // 只收掉没露出来的那截：全收的话画面越过了新的底，一下掉下去
        case .asked: fill(offset.end - offset.read)
        case .reopened: held = nil
        }
        guard cause == .reopened else { return slide() }
        follow.wrappedValue.departed()
        toEnd(reader)
        settle(reader, animated: false)
    }

    static var start: String { "chat.start" }
    static var end: String { "chat.end" }

    /// 不写进滚动位置（`position`）：那里存着的点
    /// 内容一变就过时了，之后哪次更新滚动区把它再用一遍，整段就退回那时的最新处（Mac 上发出一句后退回发送前、之后的全在下面看不见）；
    /// 每长一下改记一次又要多排一遍版。也不用滚动位置的"滚到底边"：存着它时内容一变高滚动区自己就一下跳过去，在对的期间、跳去某一条之后都不该跟。
    func toEnd(_ reader: ScrollViewProxy) { reader.scrollTo(Self.end, anchor: .bottom) }
}
