import CueStore
import CueSync
import Foundation
import Observation

@Observable
final class SpeechClock {
    private(set) var moment: Speech.Moment
    @ObservationIgnored private var waiting: [Awaited] = []
    @ObservationIgnored private var alarm: Task<Void, Never>?
    @ObservationIgnored private let alwaysReachable: Bool
    @ObservationIgnored private let timing: Timing

    nonisolated struct Awaited: Equatable, Sendable {
        let deadline: Date
        let host: String
    }

    /// `sync`：nil 是没有同步的库，说不过去，里面也只有本机写的，都是新的
    init(localHost: String?, sync: SyncState?, alwaysReachable: Bool, timing: Timing) {
        self.alwaysReachable = alwaysReachable
        self.timing = timing
        let now = timing.now()
        moment = Speech.Moment(now: now, reachableSince: alwaysReachable || sync?.reachesMac == true ? now : nil, hearsOthers: alwaysReachable || sync?.hearsOthers != false, localHost: localHost)
    }

    func follow(_ sync: SyncState) {
        guard !alwaysReachable else { return }
        if moment.hearsOthers != sync.hearsOthers { moment.hearsOthers = sync.hearsOthers }
        if sync.reachesMac != (moment.reachableSince != nil) { restart(reachable: sync.reachesMac) }
    }

    /// 回到前台：挂起的那段什么都收不到，回执的时限从此刻重新算
    func returned() {
        guard !alwaysReachable, moment.reachableSince != nil else { return }
        restart(reachable: true)
    }

    /// 那台醒了，回执的时限从此刻算
    func setAsleep(_ host: String?) {
        guard host != moment.asleep else { return }
        moment.asleep = host
        if host == nil { returned() } else { schedule() }
    }

    private func restart(reachable: Bool) {
        let now = timing.now()
        (moment.now, moment.reachableSince) = (now, reachable ? now : nil)
        schedule()
    }

    func track(_ waiting: [Awaited]) {
        guard waiting != self.waiting else { return }
        self.waiting = waiting
        schedule()
    }

    private func schedule() {
        alarm?.cancel()
        let deadlines = waiting.map { Speech.patient($0.deadline, host: $0.host, at: moment) }
        let now = timing.now()
        if deadlines.contains(where: { $0 > moment.now && $0 <= now }) { moment.now = now }
        guard let next = deadlines.filter({ $0 > now }).min() else { return }
        alarm = Task { [weak self, timing] in
            guard (try? await timing.sleepUntil(next)) != nil else { return }
            self?.schedule()
        }
    }
}

extension AppServices {
    func startSpeechClock() {
        follow(stopping: { String(localized: "消息已停止更新送达状态") }, stopsWork: true, restartable: true) {
            for try await open in self.store.observe({ store in
                let requests = try store.deliveryRequests().filter(\.isOpen)
                let cueHost = try store.cueProfile()?.hostID
                let toCue = try store.cueMessagesToDeliver().filter { $0.author == .known(.you) }
                let waiting = requests.compactMap { request in Speech.deadline(request).map { SpeechClock.Awaited(deadline: $0, host: request.hostID) } }
                // 不在线的那台回来之前不会有回音，不为它勤拉
                let active = try requests.contains { try store.macOnline($0.hostID) && Speech.trip($0, at: .always(at: store.timing.now())).inTransit }
                let asleep = try cueHost.flatMap { try store.offMacs().contains($0) ? $0 : nil }
                return OpenSpeech(open: active || !toCue.isEmpty, waiting: waiting, asleep: asleep)
            }) {
                self.hasOpenDeliveries = open.open
                self.speechClock.setAsleep(open.asleep)
                self.speechClock.track(open.waiting)
            }
        }
    }

    private nonisolated struct OpenSpeech: Equatable, Sendable {
        var open: Bool
        var waiting: [SpeechClock.Awaited]
        var asleep: String?
    }

    var speech: Speech.Moment { speechClock.moment }
}
