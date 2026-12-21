import CueStore
import Foundation
import Observation

/// Cue 此刻的样子：是共用的那次读取（`SessionFeed.Page`）里 Cue 的那一份，不另读库；`CueWatch` 经 `watch` 登记、小组件与实时活动经 `cueUpdates` 跟着它。
@Observable
final class CueFeed {
    typealias Read = CueReading.Read

    nonisolated struct Seen: Sendable {
        var read: Read
        var moment: Speech.Moment
        var local: CueNow.Local
    }

    private(set) var read: Read
    private(set) var failure: (any Error)?
    /// 界面上跟着 Cue 的各处（`CueWatch`，一个窗口一处）：每份新的读出连同它来自的提交（`Observed.commit`）当场交给它，Cue 的页头、头像同会话条、看板在同一帧变。
    /// 不经 `cueUpdates`：`Observations` 与流各隔一跳、各排在一帧之后，头像为这次变化烘的反应动画正落在看板换列飞的头几帧之间，换了列的卡在原处停一下才飞。
    @ObservationIgnored private var watchers: [UUID: (Read, Int) -> Void] = [:]

    /// 每个跟着 Cue 的工作区（一个窗口一个）各登记一份，退出时拿掉自己那份。
    func watch(_ body: @escaping (Read, Int) -> Void) -> UUID {
        let id = UUID()
        watchers[id] = body
        return id
    }

    func unwatch(_ id: UUID) { watchers[id] = nil }

    init(_ start: Read) {
        read = start
    }

    /// 共用读取的这一份里 Cue 那部分变了才算一份新的读出（同原来自己跟着库时：读出没变不交）。
    func receive(_ next: Read, commit: Int) {
        guard next != read else { return }
        read = next
        for watcher in watchers.values { watcher(next, commit) }
    }

    /// 跟随起来之前换一份起点（`SessionFeed.catchUp`）：还没有谁在跟，不算一份新的读出。
    func restart(_ start: Read) { read = start }

    func fail(_ error: any Error) { failure = error }

    func resume() { failure = nil }

    fileprivate func updates(_ services: AppServices) -> AsyncThrowingStream<Seen, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                for await (read, moment, local, failure, _) in Observations({ (self.read, services.speech, services.cueLocal, self.failure, DebugHooks.cueNow) }) {
                    if let failure { return continuation.finish(throwing: failure) }
                    continuation.yield(Seen(read: read, moment: moment, local: local))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

extension AppServices {
    func cueUpdates() -> AsyncThrowingStream<CueFeed.Seen, any Error> {
        startSessionFeed()
        return cueFeed.updates(self)
    }
}
