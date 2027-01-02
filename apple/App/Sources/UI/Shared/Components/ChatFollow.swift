import SwiftUI

/// 对话停在哪只有两种：跟着最新（`following`），或他自己翻到的地方（正在读的那一处不动，`ChatAnchor`）。
/// 跟着最新时停在内容的哪，只由此刻的内容算（`ChatOffset.Place.newest`）：末尾贴着底，从头看的那一条的头一行最多走到顶上。
/// 状态、正文、文件谁先到、他什么时候来，算出来都是同一处：打开、回来、看着它答完不各跳各的。
nonisolated struct ChatFollow: Equatable {
    private(set) var atNewest = true
    private(set) var nearOldest = false
    private(set) var prepending = false
    /// 要回最新处、还没动身（`ChatScroll.toNewest`）：这时他还在原处，底下长出来的不跟
    private(set) var toNewest: ToNewest?
    private(set) var jump: Jump?
    private(set) var seeking: Target?
    private(set) var arrival = Arrival.owed
    /// 看过去了的那条：不再从它的头一行停
    private var passed: UUID?
    /// 正停在它的头一行上、末尾还在下面的那条：他没动之前一直停在那里，上面的变了、底下又来了都不挪
    private var stands: UUID?
    /// 冲着哪一条来的（点一件做完的任务进来，停在它做完的那一行）：摆在正中，他自己动之前底下来了什么都不挪开
    private(set) var toward: UUID?
    private var opened: Set<UUID> = []
    private var revealed = false
    private(set) var deferred = false
    private var unheld = false
    static let slack: CGFloat = 24

    init(toward: UUID? = nil) { self.toward = toward }

    var wantsEarlier: Bool { nearOldest && !prepending }

    /// 没自己翻开：在最新处，或还在来时停的那一处
    var rests: Bool { opened.isEmpty && (atNewest || arrival != .steered) }

    var showsHeader: Bool { rests || revealed }

    var target: Target? { jump?.target }

    /// 这一趟来看停好了没有。`owed`：还没（没在看，正和 iCloud 对着，或还没量到真停在那里），内容怎么变都重新停；`landed`：停好了；
    /// `steered`：他自己动了（滚、点两步、跳去某一条、发了一句），听他的。
    enum Arrival { case owed, landed, steered }

    /// 滚过去的那一帧画好之前（`flying`）读数还报着跳之前的位置，不能按它认落没落在最新处。
    enum Jump: Equatable {
        case flying(Target), landed(Target)

        var target: Target {
            switch self {
            case .flying(let target), .landed(let target): target
            }
        }
    }

    struct Target: Equatable {
        let id: UUID
        /// 那一条里的哪份作品；收着的、没给的就是那一条
        var work: UUID?
        var landing = Landing.flash
        let request = UUID()

        /// 那一条的几成处对着可见区的几成处
        var share: CGFloat { landing.share }
    }

    enum Landing {
        case flash, step

        var share: CGFloat { self == .flash ? 0.5 : 0 }
    }

    struct ToNewest: Equatable {
        /// `caught`：和 iCloud 对着时来的先没跟（`deferred`），对完了
        enum Cause { case sent, asked, caught, reopened }

        let cause: Cause
        /// 从头看的那条不用再停：正停在它的头一行上，或他自己又说了一句
        let passes: Bool
        let request = UUID()
    }

    /// 跟着最新时从哪条看起
    func start(_ latest: UUID?) -> UUID? {
        stands ?? toward ?? ((atNewest || arrival == .owed) && latest != passed && toNewest?.passes != true ? latest : nil)
    }

    /// 从 `start` 看起时它停在可见区的几成处：同跳过去的一样
    func share(of start: UUID?) -> CGFloat { (start != nil && start == toward ? Landing.flash : .step).share }

    /// `start` 看过去了；此刻没有要从头看的，之前看过的照旧记着：他接着说的那句撤回了，那条又成了最新的
    mutating func pass(_ start: UUID?) { (passed, toward) = (start ?? passed, nil) }

    /// `start`：停在它的头一行上，末尾还没露出来；停在末尾的没有
    mutating func land(on start: UUID?) {
        guard arrival == .owed else { return }
        (arrival, stands) = (.landed, start)
        if start != nil { atNewest = false }
    }

    /// 停着的那一句认不出来了（在跑的那一轮又说了下一段）：他还在读，留在原处
    mutating func unstand() { stands = nil }

    /// 他走开了：没翻开别处的，再来时重新停
    mutating func leave() { if rests { (arrival, stands) = (.owed, nil) } }

    /// `near`：在该停的那一处；`start`：那是它的头一行，末尾还没露出来
    mutating func scrolled(atNewest near: Bool, on start: UUID? = nil, nearOldest: Bool, byUser: Bool) {
        self.nearOldest = nearOldest
        if near, !flying, opened.isEmpty {
            settle()
            guard let start else {
                // 他自己滚到了底，攒着的都看到了
                if byUser { deferred = false }
                return
            }
            atNewest = false
            if arrival != .owed { (arrival, stands) = (.landed, start) }
        } else if byUser, toNewest == nil {
            atNewest = false
            revealed = false
            (arrival, stands) = (.steered, nil)
        }
    }

    mutating func stay(_ key: UUID, _ open: Bool) {
        guard open else {
            opened.remove(key)
            return
        }
        if rests {
            atNewest = false
            revealed = true
        }
        // 他已经在看了，这一趟不再替他停：和 iCloud 对着时点开一块，画面留在原处
        if arrival == .owed { arrival = .landed }
        opened.insert(key)
        (stands, toNewest) = (nil, nil)
    }

    /// 他动手滚起来了：正要去哪都不去了。`start`：他从那条的头一行滚开了。`away`：底下还有没露出来的。跟着最新的滚远了（`ContentLift.strays`）、点状态栏回顶、翻页才算离开（`leaves`）
    mutating func steer(past start: UUID?, away: Bool, leaves: Bool) {
        let leaves = leaves || away && !pinned
        pass(start)
        jump = nil
        toNewest = nil
        opened = []
        (arrival, stands) = (.steered, nil)
        guard leaves else { return }
        atNewest = false
        revealed = false
    }

    /// 停在该停的那一处，内容怎么变都由规则定
    var following: Bool { (atNewest || stands != nil || arrival == .owed) && toNewest == nil }

    /// 归最新处的规则管：底下没有攒着的
    var pinned: Bool { following && (stands != nil || !deferred) }

    mutating func deferGrowth(holding: Bool) { if holding, !unheld, stands == nil { deferred = true } }

    /// 开始和 iCloud 对、对完了。攒着没跟的，对完一次过去；还没动身又对上了，并进下一次。他自己要去的（发出、点 ↓）照去
    mutating func holdingChanged(_ holding: Bool) {
        unheld = false
        if holding, toNewest?.cause == .caught {
            (deferred, toNewest) = (true, nil)
        } else if !holding, deferred {
            deferred = false
            if following { toNewest = ToNewest(cause: .caught, passes: false) }
        }
    }

    mutating func reveal() {
        if !atNewest { revealed = true }
    }

    mutating func jumpToNewest() { returnToNewest(.asked) }

    mutating func sent() { returnToNewest(.sent) }

    private mutating func returnToNewest(_ cause: ToNewest.Cause) {
        toNewest = ToNewest(cause: cause, passes: cause == .sent || rests)
        (arrival, toward) = (.steered, nil)
        settle()
        opened = []
        deferred = false
        unheld = true
    }

    /// 藏了一阵又露出来（Cue 页翻到对话）：同刚打开一样重新停，不是他要去的，不滑过去。
    mutating func reopen() {
        settle()
        opened = []
        deferred = false
        (arrival, passed) = (.owed, nil)
        toNewest = ToNewest(cause: .reopened, passes: false)
    }

    /// 动身了：滚动位置这就到最新处
    mutating func departed() { toNewest = nil }

    mutating func willPrepend() { prepending = true }

    mutating func prepended(nearOldest: Bool) {
        prepending = false
        self.nearOldest = nearOldest
    }

    mutating func seek(_ id: UUID, work: UUID? = nil, landing: Landing = .flash) {
        (arrival, toward) = (.steered, nil)
        seeking = Target(id: id, work: work, landing: landing)
    }

    /// 去看一份作品的（从作品页点回来），页头留着：接着还要回去看下一份
    mutating func jump(to target: Target) {
        (atNewest, stands) = (false, nil)
        revealed = target.work != nil
        toNewest = nil
        jump = .flying(target)
    }

    /// `near`：滚动区此刻离最新处够不够近，不按最后一次读数——跳的那一帧里读数接连变好几次时系统会丢掉后面的，
    /// 按旧的认成"还贴着最新"，人停在上面却又跟着最新走。
    mutating func arrived(at target: Target, atNewest near: Bool) {
        guard jump == .flying(target) else { return }
        if near, opened.isEmpty { settle() } else { jump = .landed(target) }
    }

    var flying: Bool { if case .flying = jump { true } else { false } }

    private mutating func settle() {
        (atNewest, stands) = (true, nil)
        revealed = false
        jump = nil
    }
}

/// 跳到对话里的某一条（`chatJump`）。按所在的对话区比较：同一个对话区每次更新换出的闭包做的是同一件事（改的是同一个 `ChatFollow`），
/// 读它的行（每轮的经过）不因换了一个闭包跟着重算；闭包本身不能比较，直接放进环境时每次更新都让读它的视图失效。
struct ChatJump: Equatable {
    let column: UUID
    let seek: (UUID) -> Void

    func callAsFunction(_ id: UUID) { seek(id) }

    nonisolated static func == (a: Self, b: Self) -> Bool { a.column == b.column }
}

struct ChatStay: Equatable {
    let column: UUID
    let stay: (UUID, Bool) -> Void

    nonisolated static func == (a: Self, b: Self) -> Bool { a.column == b.column }
}

nonisolated enum ChatLayout {
    static let edge: CGFloat = 16

    static func margin(_ width: CGFloat, readingWidth: CGFloat, inset: CGFloat) -> CGFloat { max(inset, (width - readingWidth) / 2 + inset) }
}

/// 他此刻在不在看这一处对话。环境里放的是对象、开合不换它（同 `PageActivity`）：按值放时每次离开、回来，对话里读环境的都重新核对一遍。
@Observable final class ChatLook {
    fileprivate(set) var on = false
    fileprivate static let none = ChatLook()
}

private struct ChatLooked: ViewModifier {
    let on: Bool
    @State private var look = ChatLook()

    func body(content: Content) -> some View { content.environment(\.chatLook, look).onChange(of: on, initial: true) { look.on = on } }
}

extension View {
    func chatLooked(_ on: Bool) -> some View { modifier(ChatLooked(on: on)) }
}

extension EnvironmentValues {
    @Entry var chatLook = ChatLook.none
    @Entry var chatHighlight: [UUID: Bool] = [:]
    /// 最新那条回答里等他定的那一句
    @Entry var chatAsk: String?
    @Entry var chatTarget: UUID?
    @Entry var chatJump: ChatJump?
    @Entry var chatStay: ChatStay?
    @Entry var chatLift: ContentLift?
    @Entry var chatHeight: CGFloat = .infinity
    @Entry var chatMargin: CGFloat = 0
}
