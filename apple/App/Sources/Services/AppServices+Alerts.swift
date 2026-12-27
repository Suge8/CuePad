#if os(macOS)
import CueStore
import Foundation

extension AppServices {
    func startAlerts() {
        follow(stopping: { String(localized: "会话提醒已停止，手机也收不到") }, restartable: true) { [store, hostID] in
            for await stops in self.sessionFeed.stops() {
                for alert in stops.alerts.sorted(by: { $0.kind == .waitingForUser && $1.kind != .waitingForUser }) {
                    // 不等发完：第一次要征求权限时系统提示可能停很久，这期间的转换照样要认出来
                    if let alerts = self.alerts { Task { await alerts.post(AlertMessage(alert), rings: alert.fresh) } }
                    if let left = alert.left { try await store.flagLeftToYou(left, host: hostID) }
                }
            }
        }
    }
}
#endif
