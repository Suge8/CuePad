import CueStore
import Foundation
import Observation

@Observable
final class CueFeed {
    typealias Read = CueReading.Read

    nonisolated struct Seen: Sendable {
        var read: Read
        var moment: Speech.Moment
        var local: CueNow.Local
        /// 比这条流上一份多出的变化都来自号不小于它的提交（`Observed.commit`）：读出没变时沿用上一份的；流的第一份从 CueFeed 的第一份读出算起，还没有读出交来时按最早算
        var commit: Int
    }

    private(set) var read: Read?
    /// `read` 是第几份读出
    @ObservationIgnored private var serial = 0
    /// 最近几份读出各自的 `Observed.commit`：几份读出在同一次 `Observations` 之前到，流只见到最后一份，要取其中最早的
    @ObservationIgnored private var commits: [(serial: Int, commit: Int)] = []
    private static let commitsKept = 64
    fileprivate(set) var failure: (any Error)?
    @ObservationIgnored fileprivate var following = false
    @ObservationIgnored private var start: Snapshot<Read>?
    @ObservationIgnored private let store: CueStore
    private let widget: Bool

    init(store: CueStore, widget: Bool) {
        self.store = store
        self.widget = widget
    }

    func latest() -> Read? {
        if let read { return read }
        start = try? store.snapshot { [widget] in try Read.read(from: $0, widget: widget) }
        return start?.value
    }

    fileprivate func follow() async {
        defer { following = false }
        let read: @Sendable (isolated CueStore) throws -> Read = { [widget] in try Read.read(from: $0, widget: widget) }
        if let start, self.read == nil { self.read = start.value }
        do {
            for try await next in store.observeCommits(from: start, read) {
                serial += 1
                commits.append((serial, next.commit))
                if commits.count > Self.commitsKept { commits.removeFirst() }
                self.read = next.value
            }
        } catch {
            failure = error
        }
    }

    fileprivate func updates(_ services: AppServices) -> AsyncThrowingStream<Seen, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var seen = 0
                var commit = Int.min
                for await (read, serial, moment, local, failure, _) in Observations({
                    (self.read, self.serial, services.speech, services.cueLocal, self.failure, DebugHooks.cueNow)
                }) {
                    if let failure { return continuation.finish(throwing: failure) }
                    if serial > seen { commit = earliest(after: seen, through: serial) }
                    seen = serial
                    if let read { continuation.yield(Seen(read: read, moment: moment, local: local, commit: commit)) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// 第 seen 份之后到第 serial 份的读出里最早的提交；早过记得的那几份就按最早算（`Int.min`），宁可当成追赶来的
    private func earliest(after seen: Int, through serial: Int) -> Int {
        guard let first = commits.first, first.serial <= seen + 1 else { return .min }
        return commits.lazy.filter { $0.serial > seen && $0.serial <= serial }.map(\.commit).min()!
    }
}

extension AppServices {
    func cueUpdates() -> AsyncThrowingStream<CueFeed.Seen, any Error> {
        if !cueFeed.following {
            cueFeed.following = true
            cueFeed.failure = nil
            follow { await self.cueFeed.follow() }
        }
        return cueFeed.updates(self)
    }
}
