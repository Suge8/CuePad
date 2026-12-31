import SwiftUI

extension ChatScroll {
    func margin(_ width: CGFloat) -> CGFloat { ChatLayout.margin(width, readingWidth: readingWidth, inset: inset) }

    var offset: ChatOffset { lift.offset }
    var anchor: ChatAnchor { lift.anchor }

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
    func bottomPadding(_ screen: CGFloat, over inset: CGFloat? = nil) -> CGFloat {
        let inset = inset ?? bottomInset
        return max(inset, held?.left(over: inset, in: screen) ?? 0)
    }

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
    /// 甩着翻时点了 ↑ ↓：叫得停的当场停下，叫不停的（Mac）等惯性走完。停没停只问滚动视图（`ContentLift.scrolled`），不等系统报：
    /// 自己叫停的它不再报（iOS 26.5、27 都是），照报来的等就一直等下去，两颗钮怎么点都不动。他又动手滚了就不去了（`ChatFollow.steer`）。
    func settled() async {
        lift.stopCoasting()
        repeat { await NextFrame.wait() } while lift.scrolled
    }

    /// 去某一条。
    func go(to target: ChatFollow.Target) {
        guard let spot = anchor.spot(of: target) else { return }
        let into = target.share * (spot.height - offset.container)
        // 比一屏还高的几份作品从头看
        lift.travel(to: spot.top + (target.work == nil ? into : min(0, into)), for: target.id)
    }

    /// 回最新处：滑过去；刚露出来的当场停好
    func toNewest(_ request: ChatFollow.ToNewest) {
        if request.passes { follow.wrappedValue.pass(start) }
        switch request.cause {
        case .sent: held = Held(height: bottomPadding(offset.container), inset: 0, screen: offset.container)
        // 只收掉没露出来的那截：全收的话画面越过了新的底，一下掉下去
        case .asked: fill(offset.end - offset.read)
        case .caught: break
        case .reopened:
            held = nil
            follow.wrappedValue.departed()
            return lift.stays()
        }
        Task {
            await settled()
            // 等的时候他又动手滚了、去了别处
            guard follow.wrappedValue.toNewest == request else { return }
            follow.wrappedValue.departed()
            lift.travel(to: offset.goal, as: request.cause == .caught ? .catchUp : .travel)
        }
    }
}
