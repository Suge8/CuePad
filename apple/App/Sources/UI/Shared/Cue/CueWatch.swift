import CueStore
import Foundation
import Observation

@Observable
final class CueWatch {
    private(set) var name = CueDigest.empty.name
    private(set) var presence = CuePresence.derive(.empty, at: .always())
    private(set) var canHear = false
    private(set) var sending = false
    private(set) var now = CueNow.empty
    private(set) var wake: Wake?
    private var transition: Transition?
    private(set) var unread = 0
    private(set) var hostID: String?
    private(set) var hostName: String?
    var draft = ComposerDraft() {
        didSet { if draft.text != oldValue.text, !draft.text.isEmpty { stir.mark(.typed) } }
    }
    /// 头像对事的反应（`CueRig.Stir`）各自最近一次的时刻
    var stir = CueMoments()
    var showsMemory = false
    var showsSchedules = false

    init(_ digest: CueDigest?, at moment: Speech.Moment, local: CueNow.Local) {
        needsBaseline = .launch(digest, arrived: nil)
        if let digest { apply(digest, at: moment, local: local) }
    }

    var beat: CueBeat {
        if let transition, transition.until > .now { return transition.beat }
        return now.beat.composing(!draft.isEmpty(accepting: .files))
    }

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

    func follow(_ services: AppServices, launching: Launching) async throws {
        for try await seen in services.cueUpdates() {
            apply(seen.read.digest, at: seen.moment, local: seen.local, catchingUp: services.syncing.isCatchingUp(on: seen.read.digest.hostID))
            if let said = seen.read.digest.lastYou?.id { launching.observed(.cue) { $0 == said } }
        }
    }

    private func apply(_ digest: CueDigest, at moment: Speech.Moment, local: CueNow.Local, catchingUp: Bool = false) {
        name = digest.name
        let presence = CuePresence.derive(digest, at: moment)
        self.presence = presence
        canHear = presence != .disabled
        sending = if case .sending = presence { true } else { false }
        noteWake(digest.woke, catchingUp: catchingUp)
        let next = AppServices.cueNow(digest, at: moment, local: local).aged(to: .now)
        switch needsBaseline {
        case .launch(let last, let arrived) where digest != last:
            if let arrived, Date.now.timeIntervalSince(arrived) > NeedsBaseline.quiet {
                needsBaseline = .settled
                if let seen = needsSeen, next.needsYou > seen { stir.mark(.needed) }
            } else {
                needsBaseline = .launch(digest, arrived: .now)
            }
        case .launch: break
        case .settled: if let seen = needsSeen, next.needsYou > seen { stir.mark(.needed) }
        }
        needsSeen = next.needsYou
        if !next.same(as: now) { show(next) }
        unread = digest.unread
        hostID = digest.hostID
        hostName = digest.hostName
    }

    @ObservationIgnored private var aging: Task<Void, Never>?
    @ObservationIgnored private var agingAt: Date?
    @ObservationIgnored private var wokeSeen: Date?
    @ObservationIgnored private var needsSeen: Int?
    @ObservationIgnored private var needsBaseline: NeedsBaseline
    @ObservationIgnored private var releasing: Task<Void, Never>?

    /// 启动时手上那份数据（缓存的或空的）与之后头一阵新到的只定"有几个会话在等你"的基线，不算有会话转成等你：
    /// 不然一打开应用、数据一到，头像就"欸？"一下。头一阵：新数据一份接一份地到（补齐同步一批批写进来、演示数据一条条写），
    /// 停下 `quiet` 秒以后再到的才算之后；之后（含回到前台时同步来的）新转成等你的照常反应。
    private enum NeedsBaseline {
        case launch(CueDigest?, arrived: Date?)
        case settled

        static let quiet: TimeInterval = 1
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
    private var at: [CueRig.Stir: Date] = [:]

    subscript(event: CueRig.Stir) -> Date? { at[event] }

    mutating func mark(_ event: CueRig.Stir, at date: Date = .now) { at[event] = date }
}
