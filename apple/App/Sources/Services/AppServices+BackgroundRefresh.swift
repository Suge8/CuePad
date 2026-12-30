#if os(iOS)
import UIKit

extension AppServices {
    /// 后台推送的一拉不经过界面的忙碌时限，也不能吞掉拉取错误再向系统报成功。
    /// 拉到的一部分也要发布：之后是否还有执行机会由系统决定，不依赖观察任务的调度。
    func refreshFromPush() async -> UIBackgroundFetchResult {
        guard let sync else { return .noData }
        let result: UIBackgroundFetchResult
        do {
            result = switch try await sync.syncNow() {
            // 追积压的那一页也是拉到了东西：报成失败，系统会少给这台后台的机会，而新设备头一遍同步正是最要它的时候
            case .newData, .catchingUp: .newData
            case .noData: .noData
            case .incomplete: .failed
            }
        } catch {
            result = .failed
        }
        // 系统交还后可能当场挂起，等不到观察：别处看过的通知在这里收（`AlertCenter.dismissSeen`）
        await alerts?.dismissSeen()
        do {
            try await snapshots.writeSnapshots()
        } catch {
            reportIssue(StartupIssue(String(localized: "小组件更新失败"), error))
            return .failed
        }
        return result
    }

    /// 岛、锁屏上点了「稍后」：记下来，换成下一件，不等 Mac 收到再推回来。App 多半在后台，交还后系统会挂起它，等标记传上去再交还。
    func setAside(_ task: UUID) async throws {
        guard try await store.setLater(task, true) else { return }
        await CueLiveActivity.skip(task)
        await sync?.push()
    }
}
#endif
