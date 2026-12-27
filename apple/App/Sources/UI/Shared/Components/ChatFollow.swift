import SwiftUI

nonisolated struct ChatFollow: Equatable {
    private(set) var atNewest = true
    private(set) var nearOldest = false
    private(set) var prepending = false
    /// 要回最新处、还没动身（`ChatScroll.slide`）：这时他还在原处，底下长出来的不跟
    private(set) var toNewest: ToNewest?
    private(set) var jump: Jump?
    private(set) var seeking: Target?
    private(set) var arrival = Arrival.landed
    /// 在滚：手还在滚、按着半路停住的画面，或惯性没走完
    var scrolling = false
    private var opened: Set<UUID> = []
    private var growingUp: [UUID: Int] = [:]
    private var withinSlack = true
    private var revealed = false
    private(set) var deferred = false
    private var unheld = false
    static let slack: CGFloat = 24

    var wantsEarlier: Bool { nearOldest && !prepending }

    var away: Bool { !atNewest && !withinSlack }

    var showsHeader: Bool { atNewest || revealed }

    var target: Target? { jump?.target }

    /// 来看对话时停在哪（`oweLanding`，只有 Cue 页要）：`owed` 该停到第一条没看过的上、还没动，`landing` 正跳过去，`landed` 停好、画出来了；
    /// `steered` 他自己动了（滚、点两步、跳去某一条、发了一句），听他的。
    enum Arrival {
        case owed, landing, landed, steered

        /// 还没停到该停的地方，眼前露着的只是路过
        var passing: Bool { self == .owed || self == .landing }
    }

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
        var landing = Landing.flash
        let request = UUID()

        /// 那一条的几成处对着可见区的几成处
        var share: CGFloat {
            switch landing {
            case .flash: 0.5
            case .read, .step: 0
            case .ask: 0.3
            }
        }
        /// 他点了要去的：滑过去、到了亮一下。自己停过去的（刚来看时没看过的那条、等他定的那一句）当场就在那里，同 `reopen`
        var flashes: Bool { landing == .flash || landing == .step }
    }

    /// `ask`：停在那条回答里等他定的那一句（`AskMark`）；它本来就在末尾一屏里时滚不动，仍停在最新处
    enum Landing { case flash, read, step, ask }

    struct ToNewest: Equatable {
        enum Cause { case sent, asked, reopened }

        let cause: Cause
        let request = UUID()
    }

    mutating func scrolled(atNewest near: Bool, nearOldest: Bool, byUser: Bool) {
        self.nearOldest = nearOldest
        withinSlack = near
        if near, !flying, opened.isEmpty {
            settle()
        } else if byUser, toNewest == nil {
            atNewest = false
            revealed = false
        }
    }

    /// 钮在底边的折叠（`RisingFold`）开合的那一段：它底下的都不动、内容朝上长，滚动区不把这段高当成末尾新长出来的。
    mutating func grow(_ key: UUID, _ growing: Bool) {
        let count = growingUp[key, default: 0] + (growing ? 1 : -1)
        growingUp[key] = count > 0 ? count : nil
    }

    var growsUp: Bool { !growingUp.isEmpty }

    /// 一块折叠离开了对话（段换成占位、气泡换下）：它的开合动画的收尾不一定还来。
    mutating func leave(_ key: UUID) {
        growingUp[key] = nil
        opened.remove(key)
    }

    mutating func stay(_ key: UUID, _ open: Bool) {
        guard open else {
            opened.remove(key)
            return
        }
        if atNewest {
            atNewest = false
            revealed = true
        }
        opened.insert(key)
    }

    /// 他动手滚起来了：正要去哪都不去了
    mutating func steer() {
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
    var following: Bool { atNewest && !scrolling && toNewest == nil }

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
        arrival = .steered
        settle()
        opened = []
        deferred = false
        unheld = true
        toNewest = ToNewest(cause: cause)
    }

    /// 藏了一阵又露出来（Cue 页翻到对话）：同刚打开一样停在最新处，不是他要去的，不滑过去。
    mutating func reopen() {
        guard !atNewest || deferred else { return }
        settle()
        opened = []
        deferred = false
        toNewest = ToNewest(cause: .reopened)
    }

    /// 动身了：滚动位置这就到最新处
    mutating func departed() { toNewest = nil }

    mutating func willPrepend() { prepending = true }

    mutating func prepended(nearOldest: Bool) {
        prepending = false
        self.nearOldest = nearOldest
    }

    mutating func seek(_ id: UUID, landing: Landing = .flash) {
        arrival = .steered
        seeking = Target(id: id, landing: landing)
    }

    mutating func oweLanding() { arrival = .owed }

    mutating func land(on first: UUID?) {
        guard arrival == .owed else { return }
        arrival = first == nil ? .landed : .landing
        if let first { seeking = Target(id: first, landing: .read) }
    }

    mutating func jump(to target: Target) {
        atNewest = false
        revealed = false
        toNewest = nil
        jump = .flying(target)
    }

    /// `near`：滚动区此刻离最新处够不够近，不按最后一次读数（`withinSlack`）——跳的那一帧里读数接连变好几次时系统会丢掉后面的，
    /// 按旧的认成"还贴着最新"，人停在上面却又跟着最新走。
    mutating func arrived(at target: Target, atNewest near: Bool) {
        guard jump == .flying(target) else { return }
        if arrival == .landing { arrival = .landed }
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
    let grow: (UUID, Bool) -> Void
    let leave: (UUID) -> Void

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
    /// 正在跳去它那里，或跳到了、还没滚开
    @Entry var chatSeeksAsk = false
    @Entry var chatTarget: UUID?
    @Entry var chatJump: ChatJump?
    @Entry var chatStay: ChatStay?
    @Entry var chatBottomInset: CGFloat = 0
    @Entry var chatLift: ContentLift?
    @Entry var chatHeight: CGFloat = .infinity
    @Entry var chatMargin: CGFloat = 0
}
