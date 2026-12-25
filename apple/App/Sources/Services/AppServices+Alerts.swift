#if os(macOS)
import CueStore
import Foundation

extension AppServices {
    func startAlerts() {
        follow(stopping: { String(localized: "会话停下来不再提示你，留给你回的也不再推到手机") }, restartable: true) { [store, hostID] in
            var tracker = SessionAlertTracker()
            for await (live, cue) in Observations({ (self.sessionFeed.live, self.sessionFeed.cue) }) {
                for alert in tracker.alerts(for: live, cue: cue) {
                    // 不等发完：第一次要征求权限时系统提示可能停很久，这期间的转换照样要认出来
                    if let alerts = self.alerts { Task { await alerts.post(AlertMessage(alert)) } }
                    if let left = alert.left { try await store.flagLeftToYou(left, host: hostID) }
                }
            }
        }
    }
}
#endif
