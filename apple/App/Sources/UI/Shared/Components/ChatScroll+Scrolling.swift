import SwiftUI

extension ChatScroll {
    func margin(_ width: CGFloat) -> CGFloat { ChatLayout.margin(width, readingWidth: readingWidth, inset: inset) }

    var pinned: Bool { follow.wrappedValue.pinned(holding: holding) }

    /// 贴着最新时对话底下让出的高先留成留白（`held`），接着长出来的先填它，填进去的那一截对话不动，填不下的才上滑；留白不自己收，等下一次长出来。
    /// 让出高的两处：发出时回复框当下收起、发出的话要等写进库才到；一轮做完小人收走、收起一格。跟着变矮的话贴着最新的整段对话先沉下去，
    /// 接着到的那句、长出的回答又把它顶上来；到时自己收的话回答显完后整段再沉一下。代价是短回答之后回复框上方空着一截，直到下一句。
    /// 看内容长高，不看 `followKey`：它还算着别的（之前那句的送达情况），可能比那句先变。
    /// 排在内容里而不是内容边距：Mac 的滚动区改边距要晚一次排版才生效，那时它自己把偏移一下挪到底，就滑不起来了。
    /// 键盘是安全区，不在这里：发出时键盘随即收起，对话跟着键盘的动画走，不留。
    /// 空着的那截只比留下的那一刻少，不比那时多：回复框之后矮了多少、键盘之后占了多少，都从里面扣（`Held`）。照那时的数留着的话，
    /// 起草长了又清掉、键盘弹起来，空着的占满剩下的那一小片，最新那句被顶出去。
    /// 叠在那一块上方的提示不在这里让：它落在对话末尾常驻的那一行的位置上（`ChatLiveSlot`）。
    struct Held {
        var height: CGFloat
        /// 留下时回复框让出多高、对话露着多高。刚发出的（`sent`）留的正是回复框要收起的那截，不从里面扣
        var inset: CGFloat
        var screen: CGFloat

        func left(over inset: CGFloat, in screen: CGFloat) -> CGFloat { height - max(0, self.inset - inset) - max(0, self.screen - screen) }
    }

    /// `screen`：对话露着多高
    func bottomPadding(_ screen: CGFloat) -> CGFloat { max(bottomInset, held?.left(over: bottomInset, in: screen) ?? 0) }

    private func hold(_ height: CGFloat) { held = height > bottomInset ? Held(height: height, inset: bottomInset, screen: offset.container) : nil }

    func keep(_ shrunk: CGFloat) { hold(bottomPadding(offset.container) + shrunk) }

    /// 长出来的先填留白，返回没填下、要滑上去的那一截。
    @discardableResult func fill(_ grown: CGFloat) -> CGFloat {
        guard held != nil, grown > 0 else { return grown }
        let padding = bottomPadding(offset.container)
        hold(padding - grown)
        return grown - min(grown, padding - bottomInset)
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
            lift.travel(to: newest, over: anchor)
        }
    }

    /// 滑到最新处要去内容的哪。到底的不报数：读数报的最新处比滚动区真用上的内容高早一步
    private var newest: CGFloat { offset.starts ? offset.newest : .infinity }

    /// 他滚着、按着，或正和 iCloud 对的时候，底下长出来的没有跟。都过去了还算跟着最新、画面却不在那里，就滑过去。
    func catchUp() { if pinned, !offset.near { slide() } }

    /// 去某一条。
    func go(to target: ChatFollow.Target) {
        guard let spot = anchor.spot(of: target) else { return }
        let into = target.share * (spot.height - offset.container)
        // 比一屏还高的几份作品从头看
        lift.travel(to: spot.top + (target.work == nil ? into : min(0, into)), over: anchor)
    }

    /// 补滚到了没有：读数报的最新处比滚动区真用上的内容高早一步（回复框一帧里接连长高两次，第二次补滚按旧的内容高被截在半路），
    /// 下一帧还没到最新处、或越过了底，就再过去。越没越过问滚动视图自己：带着动画收起的途中，读数报的已经是收完后的底；停在头一行上的底下还有，只能看读数。
    /// 只补一次，不轮询。`after`：带着动画变的，等它走完再核对。
    /// 在上面排开一段后停回最新处（`prepending`）也会被截在半路（打开时排开的那一段与上一次上滑挤在相邻两帧），那时不带动画：正在读的就是最新处，不该看到一段滑动。
    func settle(_ reader: ScrollViewProxy, animated: Bool = true, after delay: TimeInterval = 0) {
        Task {
            try? await Task.sleep(for: .seconds(delay))
            await NextFrame.wait()
            guard pinned, sliding == nil, offset.starts ? !offset.placed : offset.read < offset.end || lift.room < -1 else { return }
            if animated { lift.travel(to: newest, over: anchor) } else { toEnd(reader) }
        }
    }

    func toNewest(_ request: ChatFollow.ToNewest, _ reader: ScrollViewProxy) {
        if request.passes { follow.wrappedValue.pass(start) }
        switch request.cause {
        case .sent: held = Held(height: bottomPadding(offset.container), inset: 0, screen: offset.container)
        // 只收掉没露出来的那截：全收的话画面越过了新的底，一下掉下去
        case .asked: fill(offset.end - offset.read)
        case .reopened: held = nil
        }
        guard request.cause == .reopened else { return slide() }
        follow.wrappedValue.departed()
        toEnd(reader)
        settle(reader, animated: false)
    }

    static var end: String { "chat.end" }

    /// 不写进滚动位置（`position`）：那里存着的点
    /// 内容一变就过时了，之后哪次更新滚动区把它再用一遍，整段就退回那时的最新处（Mac 上发出一句后退回发送前、之后的全在下面看不见）；
    /// 每长一下改记一次又要多排一遍版。也不用滚动位置的"滚到底边"：存着它时内容一变高滚动区自己就一下跳过去，在对的期间、跳去某一条之后都不该跟。
    /// 它到下一次更新才生效，所以当场也放一次，并记下这一帧归过位（`ContentLift.Mark`）。到那时回复框可能刚量出高、可见区已经变了，
    /// 所以请求本身就是那条规则（`ChatOffset.Place.newest`）：要那一条的头一行到顶上，底下不够长时滚动区自己停在末尾。
    func toEnd(_ reader: ScrollViewProxy) {
        if offset.starts {
            if let start, anchor.begins(at: start) { reader.scrollTo(start, anchor: .top) }
        } else {
            reader.scrollTo(Self.end, anchor: .bottom)
        }
        lift.follow(to: offset.newest, glides: false)
    }
}
