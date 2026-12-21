import CueStore
import Foundation
import Observation

/// Cue 此刻的样子：是共用的那次读取（`SessionFeed.Page`）里 Cue 的那一份，不另读库；`CueWatch` 经 `watch` 登记、小组件与实时活动经 `cueUpdates` 跟着它。
@Observable
final class CueFeed {
    typealias Read = CueReading.Read

    nonisolated struct Seen: Sendable {
        var read: Read
        /// 这份读出至少反映到的提交号（`Observed.version`）：小组件拿它与自己另读的那份比新旧
        var version: Int
        var moment: Speech.Moment
        var local: CueNow.Local
    }

    private(set) var read: Read
    @ObservationIgnored private(set) var version: Int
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

    init(_ start: Read, version: Int) {
        read = start
        self.version = version
    }

    /// 共用读取的这一份里 Cue 那部分变了才算一份新的读出（同原来自己跟着库时：读出没变不交）。
    func receive(_ next: Read, commit: Int, version: Int) {
        self.version = version
        guard next != read else { return }
        read = next
        for watcher in watchers.values { watcher(next, commit) }
    }

    /// 跟随起来之前换一份起点（`SessionFeed.catchUp`）：还没有谁在跟，不算一份新的读出。
    func restart(_ start: Read, version: Int) {
        read = start
        self.version = version
    }

    fileprivate func updates(_ services: AppServices) -> AsyncStream<Seen> {
        AsyncStream { continuation in
            let task = Task {
                for await (read, version, moment, local, _) in Observations({ (self.read, self.version, services.speech, services.cueLocal, DebugHooks.cueNow) }) {
                    continuation.yield(Seen(read: read, version: version, moment: moment, local: local))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

extension AppServices {
    func cueUpdates() -> AsyncStream<CueFeed.Seen> {
        startSessionFeed()
        return cueFeed.updates(self)
    }
}
