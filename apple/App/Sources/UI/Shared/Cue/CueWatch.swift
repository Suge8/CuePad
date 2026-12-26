import CueStore
import Foundation
import Observation

@Observable
final class CueWatch {
    private(set) var name = CueDigest.empty.name
    private(set) var presence = CuePresence.derive(.empty, at: .always())
    private(set) var canHear = false
    private(set) var sending = false
    private(set) var now = CueNow.empty { didSet { (tally, steady) = (now.tally, transition?.beat ?? now.beat) } }
    /// `now` 里的那几个数、那一拍，各单记一份：别的会话每走一步 `now` 都变（各行的起始时刻），只看这两样的地方不跟着重算（整张 Cue 页也看数：`face`）。
    private(set) var tally = CueNow.empty.tally
    /// 接力的光还在路上时停在出发那一拍（`transition`）。
    private var steady = CueNow.empty.beat
    private(set) var wake: Wake?
    private var transition: Transition? { didSet { steady = transition?.beat ?? now.beat } }
    private(set) var unread = 0
    private(set) var hostID: String?
    private(set) var hostName: String?
    var draft = ComposerDraft() {
        didSet {
            guard draft.text != oldValue.text, !draft.text.isEmpty else { return }
            stir.mark(.typed)
            stay()
        }
    }
    /// 头像对事的反应（`CueLine.Stir`）各自最近一次的时刻
    var stir = CueMoments()
    /// Cue 举着它记得的（`CueMemorySheet`）。底下原来那面（`under`）还在，放下就回到那面。
    private var raised = false
    /// 这一次举起来的时刻：之后 Cue 说的、记的，在纸底下、纸上当场看得见
    private(set) var raisedAt = Date.distantFuture
    /// 正在改的那条记忆
    var editing: CueMemoryLine?
    /// 改好了、还在写进库的：写成之前照新的字画，不闪回改之前的。认的是改的那一版（`old`）：撤销找回来的是新的一版，照它自己的字画
    var saving: (old: CueMemoryLine, new: CueMemoryLine)?
    var showsSchedules = false
    private var settled = false
    private var stand = Visit.away(asked: nil)
    private let launching: Launching

    /// 他此刻在不在看 Cue 页（`CueViewing.visiting`）、看哪面。
    private enum Visit {
        /// 不在看。asked：点名要看哪面（`turn`），下一次来就是它
        case away(asked: CueFace?)
        /// 正看着这面。raises：来的时候没有等你的，他也还没动过，追赶同步这时才带回来的就举起来；眼前新冒出来的不算，见到就作罢
        case here(CueFace, raises: Bool)
    }

    init(_ digest: CueDigest, at moment: Speech.Moment, local: CueNow.Local, launching: Launching) {
        self.launching = launching
        apply(digest, at: moment, local: local)
    }

    /// 此刻来的话先看哪面：有等你的就先看它们。你最后说的那句还没有着落（正在写进库，它没答，或答了你没读）时先看对话：回来是看它怎么答的。
    var arriving: CueFace { DebugHooks.cueFace ?? (tally.needsYou > 0 && settled && !launching.contains(.cue) ? .hold : .talk) }

    var face: CueFace { raised ? .memory : under }

    /// 不在看时按此刻的情形备着，回来时已经画好；来了就定住，不随等你的件数、Cue 开口自己换：正看着的东西不该在手底下变。
    /// 只有不在眼前时发生、来了才同步到的补一下（`Visit.here`）。
    private var under: CueFace {
        switch stand {
        case .away(let asked): asked ?? arriving
        case .here(let face, _): face
        }
    }

    var visiting: Bool { if case .here = stand { true } else { false } }

    /// 他正拉着换面（滚到头还往外拉，`PullPast`）：从哪面往哪面、走了几成。没在拉是 nil，停在 `face`。
    struct Pull {
        let from, to: CueFace
        let part: CGFloat
    }
    private(set) var pulled: Pull?

    /// 这一面此刻露出几成。拉着时每一下都变：只给画它的那一小层读。
    func shown(_ side: CueFace) -> CGFloat {
        guard let pulled else { return face == side ? 1 : 0 }
        return side == pulled.from ? 1 - pulled.part : side == pulled.to ? pulled.part : 0
    }

    /// 从这一面往外拉，外面是哪面。
    func beyond(_ side: CueFace) -> CueFace {
        switch side {
        case .hold: .talk
        case .talk: .hold
        case .memory: under
        }
    }

    /// 从 side 那面往外拉了几成。过半就算换过去（点按、键盘、读屏跟着换），拉回来也跟着回来；松手由 `turn` 落到一头。
    func pull(_ part: CGFloat, from side: CueFace) {
        guard visiting else { return }
        let to = beyond(side), part = min(part, 1), near = part > 0.5 ? to : side
        pulled = Pull(from: side, to: to, part: part)
        if near == face { stay() } else { front(near) }
    }

    /// 来了、走了。走了就放下记忆，下次来先看要紧的；字改到一半的留着。
    func visit(_ on: Bool) {
        if !on {
            pulled = nil
            if editing == nil { raised = false }
        }
        switch stand {
        case .away(let asked) where on: stand = .here(asked ?? arriving, raises: asked == nil && tally.needsYou == 0)
        case .here where !on: stand = .away(asked: nil)
        default: break
        }
    }

    /// 他换一面、点开它的通知、打给它：不在看时也记着，下一次来看的就是它。
    func turn(to face: CueFace) {
        pulled = nil
        front(face)
    }

    /// 他要看它记得的。
    func raise() {
        raisedAt = .now
        turn(to: .memory)
    }

    private func front(_ face: CueFace) {
        raised = face == .memory
        guard !raised else { return stay() }
        stand = visiting ? .here(face, raises: false) : .away(asked: face)
    }

    /// 他对它说了一句：正看着就去对话里；举着记忆时不翻走，看着它改。不在看时不用记，那句有着落之前来都先看对话（`arriving`）。
    func spokenTo() { if visiting, !raised { turn(to: .talk) } }

    /// 他在看眼前这面了（滚了、往回翻、打字、读满了一会儿）：不再替他换。
    func stay() { if case .here(let face, true) = stand { stand = .here(face, raises: false) } }

    var beat: CueBeat { transition == nil ? steady.composing(!draft.isEmpty(accepting: .files)) : steady }

    /// 不经 `beat`：它还看草稿，打一个字就变一次
    var asleep: Bool { steady == .away }

    private struct Transition {
        let beat: CueBeat
        let until: Date
    }

    struct Send {
        let at: Date
        let beat: CueBeat
    }

    struct Wake: Equatable {
        let at: Date
        let seen: Date
        let sessions: [String]
    }

    func sent(_ event: Send) {
        stir.mark(.said, at: event.at)
        hold(event.beat, until: event.at.addingTimeInterval(RelayFlight.launchLanding))
    }

    /// 读出当场交来（`CueFeed.watch`），钟面与本机的情形变了再按手上这份读出重算。
    /// commit：比上一份读出多出的变化来自号不小于它的提交（`Observed.commit`）；跟上之前到的那几份没见过各自的号，按最早算，宁可当成追赶来的。
    func follow(_ services: AppServices) async {
        #if os(macOS)
        services.sessionWaiting = { [weak self] sessionID, waiting in self?.sessionWaiting(sessionID, waiting) }
        #endif
        services.startSessionFeed()
        var commit = Int.min
        let feed = services.cueFeed
        func take(_ digest: CueDigest, at moment: Speech.Moment, local: CueNow.Local) {
            apply(digest, at: moment, local: local) { services.syncing.fromCatchUp(commit, on: $0) }
            if let said = digest.lastYou?.id { launching.observed(.cue) { $0 == said } }
        }
        let token = feed.watch { read, at in
            commit = at
            take(read.digest, at: services.speech, local: services.cueLocal)
        }
        defer { feed.unwatch(token) }
        for await (moment, local, _) in Observations({ (services.speech, services.cueLocal, DebugHooks.cueNow) }) {
            take(feed.read.digest, at: moment, local: local)
        }
    }

    /// catchingUp：这次多出的、那台 Mac 来的变化是不是追赶同步带回来的（`SyncDriver.fromCatchUp`）
    private func apply(_ digest: CueDigest, at moment: Speech.Moment, local: CueNow.Local, catchingUp: (String?) -> Bool = { _ in false }) {
        name = digest.name
        let presence = CuePresence.derive(digest, at: moment)
        self.presence = presence
        canHear = presence != .disabled
        sending = if case .sending = presence { true } else { false }
        noteWake(digest.woke, catchingUp: catchingUp(digest.hostID))
        let asked = noteAsking(digest.tally.waiting, here: local.here, catchingUp: catchingUp)
        let left = noteLeft(digest.state?.left ?? [], replies: digest.tally.replies, catchingUp: catchingUp(digest.hostID))
        if asked || left { stir.mark(.needed) }
        let next = AppServices.cueNow(digest, at: moment, local: local).aged(to: .now)
        if !next.same(as: now) { show(next) }
        unread = digest.unread
        settled = digest.settled
        if case .here(_, true) = stand, tally.needsYou > 0 {
            let hosts = digest.tally.waiting.map(\.session.hostID) + digest.tally.replies.map(\.session.hostID)
            if !hosts.contains(where: { catchingUp($0) }) { stay() } else if arriving == .hold { turn(to: .hold) }
        }
        hostID = digest.hostID
        hostName = digest.hostName
    }

    @ObservationIgnored private var aging: Task<Void, Never>?
    @ObservationIgnored private var agingAt: Date?
    @ObservationIgnored private var wokeSeen: Date?
    /// 上一次读出时在等你的会话（`CueTally.waiting`，Cue 自己会答的问题不在里面）与它们在哪台 Mac；nil 是还没读过
    @ObservationIgnored private var asking: [String: String]?
    /// 本机会话桥亲眼看到转成等你、库里还没算它在等你的会话
    @ObservationIgnored private var turned: Set<String> = []
    /// 上一次读出时 Cue 记下的"留给你回"（`CueState.left`）；nil 是还没读过
    @ObservationIgnored private var leftSeen: Set<CueLeft>?
    @ObservationIgnored private var releasing: Task<Void, Never>?

    /// 有会话转成在等你（问你）：同一个会话这次读出在等你、上一次不在。
    /// 本机的会话只认会话桥亲眼看到转过来的（`sessionWaiting`）：库里本机会话的状态是上次关 App 前留下的，
    /// 关着时转成等你、启动后重连报上来的，在库里看着也像刚转过来。别的设备的会话由追赶同步带回来的不算（那是不在眼前时发生的）。
    private func noteAsking(_ waits: [CueTally.Wait], here: String?, catchingUp: (String?) -> Bool) -> Bool {
        let now = Dictionary(waits.map { ($0.session.sessionID, $0.session.hostID) }) { first, _ in first }
        defer { asking = now }
        guard let before = asking else { return false }
        var stirred = false
        for (sessionID, host) in now where before[sessionID] == nil {
            if host == here {
                stirred = turned.remove(sessionID) != nil || stirred
            } else if !catchingUp(host) {
                stirred = true
            }
        }
        return stirred
    }

    /// Cue 把一个会话留给你回：它记下的那份（`CueState.left`，Cue 的工具在 `cuepad mcp` 进程里写、值班时自动留的在本进程写）这次多了一条，
    /// 且这个会话算在等你回里。照库里这份判，住 Cue 的 Mac 与别的设备一样；按会话状态推算出来的"留给你"不在这份里，两头都不算。
    private func noteLeft(_ left: [CueLeft], replies: [CueTally.Reply], catchingUp: Bool) -> Bool {
        let now = Set(left)
        defer { leftSeen = now }
        guard let before = leftSeen, !catchingUp else { return false }
        let counted = Set(replies.map(\.session.sessionID))
        return now.subtracting(before).contains { counted.contains($0.sessionID) }
    }

    /// 本机会话桥看到一个会话转成等你（waiting）或离开等你：库里已算它在等你就"欸？"，还没算就等读出来再说；离开了就作罢（Cue 答掉了、结束了）
    func sessionWaiting(_ sessionID: String, _ waiting: Bool) {
        guard waiting else {
            turned.remove(sessionID)
            return
        }
        if asking?[sessionID] != nil { stir.mark(.needed) } else { turned.insert(sessionID) }
    }

    private func noteWake(_ woke: CueDigest.Woke?, catchingUp: Bool) {
        guard let seen = wokeSeen else { return wokeSeen = woke?.at ?? .distantPast }
        guard let woke, woke.at > seen else { return }
        wokeSeen = woke.at
        guard let sessions = woke.sessions, !catchingUp else { return }
        let next = Wake(at: woke.at, seen: .now, sessions: sessions)
        wake = next
        hold(beat, until: next.seen.addingTimeInterval(RelayFlight.wakeLanding))
    }

    private func hold(_ snapshot: CueBeat, until end: Date) {
        let active = transition.flatMap { $0.until > .now ? $0 : nil }
        let end = max(active?.until ?? end, end)
        transition = Transition(beat: active?.beat ?? snapshot, until: end)
        releasing?.cancel()
        releasing = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(end.timeIntervalSinceNow), tolerance: .zero)) != nil else { return }
            self?.transition = nil
        }
    }

    /// 下一次过期的时刻没变就留着原来的计时：取消了的 `Task.sleep` 要到原定时刻才放掉它的计时器（`CueStore+Observe` 同一处理），
    /// 每次变化都重建，流式时每秒留下一两个挂到那一刻（常是十分钟后）的计时器。睡到钟面过了那一刻才换下一个，不然换回同一时刻就不再计时。
    private func show(_ next: CueNow) {
        now = next
        let at = next.nextChange(after: .now)
        guard at != agingAt else { return }
        agingAt = at
        aging?.cancel()
        guard let at else { return }
        aging = Task { [weak self] in
            while Date.now < at {
                guard (try? await Task.sleep(for: .seconds(at.timeIntervalSinceNow))) != nil else { return }
            }
            guard let self else { return }
            show(now.aged(to: at))
        }
    }
}

struct CueMoments: Equatable {
    private var at: [CueLine.Stir: Date] = [:]

    subscript(event: CueLine.Stir) -> Date? { at[event] }

    mutating func mark(_ event: CueLine.Stir, at date: Date = .now) { at[event] = date }
}
