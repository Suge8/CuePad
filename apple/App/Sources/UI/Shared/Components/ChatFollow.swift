import SwiftUI

/// 对话停在哪只有两种：跟着最新（`following`），或他自己翻到的地方（正在读的那一处不动，`ChatAnchor`）。
/// 跟着最新时停在内容的哪，只由此刻的内容算（`ChatOffset.Place.newest`）：末尾贴着底，从头看的那一条的头一行最多走到顶上。
/// 状态、正文、文件谁先到、他什么时候来，算出来都是同一处：打开、回来、看着它答完不各跳各的。
nonisolated struct ChatFollow: Equatable {
    private(set) var atNewest = true
    private(set) var nearOldest = false
    private(set) var prepending = false
    /// 要回最新处、还没动身（`ChatScroll.slide`）：这时他还在原处，底下长出来的不跟
    private(set) var toNewest: ToNewest?
    private(set) var jump: Jump?
    private(set) var seeking: Target?
    private(set) var arrival = Arrival.owed
    /// 看过去了的那条：不再从它的头一行停
    private var passed: UUID?
    /// 在滚：手还在滚、按着半路停住的画面，或惯性没走完
    var scrolling = false
    private var opened: Set<UUID> = []
    private var withinSlack = true
    private var revealed = false
    private(set) var deferred = false
    private var unheld = false
    static let slack: CGFloat = 24

    var wantsEarlier: Bool { nearOldest && !prepending }

    var away: Bool { !atNewest && !withinSlack }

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
        var share: CGFloat { landing == .flash ? 0.5 : 0 }
    }

    enum Landing { case flash, step }

    struct ToNewest: Equatable {
        enum Cause { case sent, asked, reopened }

        let cause: Cause
        /// 从头看的那条不用再停：正停在它的头一行上，或他自己又说了一句
        let passes: Bool
        let request = UUID()
    }

    /// 跟着最新时从哪条看起
    func start(_ start: UUID?) -> UUID? {
        (atNewest || arrival == .owed) && start != passed && toNewest?.passes != true ? start : nil
    }

    /// `start` 看过去了
    mutating func pass(_ start: UUID?) { passed = start }

    mutating func land() { if arrival == .owed { arrival = .landed } }

    /// 他走开了：没翻开别处的，再来时重新停
    mutating func leave() { if rests { arrival = .owed } }

    /// `near`：在该停的那一处；`below`：那是从头看的那一条的头一行，末尾还没露出来
    mutating func scrolled(atNewest near: Bool, below: Bool = false, nearOldest: Bool, byUser: Bool) {
        self.nearOldest = nearOldest
        withinSlack = near && !below
        if near, !flying, opened.isEmpty {
            settle()
            guard below else { return }
            atNewest = false
            if arrival == .steered { arrival = .landed }
        } else if byUser, toNewest == nil {
            atNewest = false
            revealed = false
            arrival = .steered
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
        opened.insert(key)
    }

    /// 他动手滚起来了：正要去哪都不去了。`start`：他从那条的头一行滚开了
    mutating func steer(past start: UUID?) {
        pass(start)
        scrolling = true
        jump = nil
        toNewest = nil
        opened = []
        arrival = .steered
        guard !withinSlack else { return }
        atNewest = false
        revealed = false
    }

    /// 停在最新处跟着走
    var following: Bool { (atNewest || arrival == .owed) && !scrolling && toNewest == nil }

    func pinned(holding: Bool) -> Bool { following && (!holding || unheld) && !deferred }

    mutating func deferGrowth(holding: Bool) -> Bool {
        guard holding, !unheld else { return false }
        deferred = true
        return true
    }

    mutating func holdingChanged(_ holding: Bool, sliding: Bool) -> Bool {
        unheld = false
        if holding, sliding {
            deferred = true
            toNewest = nil
        }
        guard !holding, deferred else { return false }
        deferred = false
        return true
    }

    mutating func reveal() {
        if !atNewest { revealed = true }
    }

    mutating func jumpToNewest() { returnToNewest(.asked) }

    mutating func sent() { returnToNewest(.sent) }

    private mutating func returnToNewest(_ cause: ToNewest.Cause) {
        toNewest = ToNewest(cause: cause, passes: cause == .sent || rests)
        arrival = .steered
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
        arrival = .steered
        seeking = Target(id: id, work: work, landing: landing)
    }

    /// 去看一份作品的（从作品页点回来），页头留着：接着还要回去看下一份
    mutating func jump(to target: Target) {
        atNewest = false
        revealed = target.work != nil
        toNewest = nil
        jump = .flying(target)
    }

    /// `near`：滚动区此刻离最新处够不够近，不按最后一次读数（`withinSlack`）——跳的那一帧里读数接连变好几次时系统会丢掉后面的，
    /// 按旧的认成"还贴着最新"，人停在上面却又跟着最新走。
    mutating func arrived(at target: Target, atNewest near: Bool) {
        guard jump == .flying(target) else { return }
        withinSlack = near
        if near, opened.isEmpty { settle() } else { jump = .landed(target) }
    }

    var flying: Bool { if case .flying = jump { true } else { false } }

    private mutating func settle() {
        atNewest = true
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

extension EnvironmentValues {
    @Entry var chatHighlight: [UUID: Bool] = [:]
    /// 最新那条回答里等他定的那一句
    @Entry var chatAsk: String?
    @Entry var chatTarget: UUID?
    /// 他此刻在不在看这一处对话
    @Entry var chatLooked = false
    @Entry var chatJump: ChatJump?
    @Entry var chatStay: ChatStay?
    @Entry var chatBottomInset: CGFloat = 0
    @Entry var chatLift: ContentLift?
    @Entry var chatHeight: CGFloat = .infinity
    @Entry var chatMargin: CGFloat = 0
}
