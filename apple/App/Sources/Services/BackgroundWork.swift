#if os(iOS)
import Synchronization
import UIKit

enum BackgroundWork {
    static func run(_ work: @MainActor () async -> Void) async {
        let end = begin()
        await work()
        end()
    }

    static func begin() -> @MainActor @Sendable () -> Void {
        // 到期回调与做完的收尾谁先到谁结束、只结束一次（到期后再结束同一个标识系统会报错）；回调先于赋值的窗口只有一瞬，用锁盒子传
        let task = Mutex(UIBackgroundTaskIdentifier.invalid)
        let end: @MainActor @Sendable () -> Void = {
            let id = task.withLock { id in
                defer { id = .invalid }
                return id
            }
            if id != .invalid { UIApplication.shared.endBackgroundTask(id) }
        }
        let id = UIApplication.shared.beginBackgroundTask(withName: "CuePad.flush") { end() }
        task.withLock { $0 = id }
        return end
    }
}
#endif
