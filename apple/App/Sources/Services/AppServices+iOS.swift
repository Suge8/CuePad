#if os(iOS)
import CueStore
import Foundation
import UIKit

extension AppServices {
    func start() {
        startCaptureIngest()
        startStrayFileCleanup()
        startDeliveryCleanup()
        startSnapshots()
        startSync()
        startRelay()
        startSpeechClock()
        startSessionFeed()
        startAccountQuotas()
        startForeground()
        follow(stopping: { String(localized: "这台设备开着哪一页不再同步给 Mac") }) { [viewer] in try await viewer.keep() }
        followFront(viewer)
        startDiagnostics()
        follow { for await ready in Observations({ self.knowsActivityState }) where ready { await self.cueActivity?.syncReady() } }
    }

    private func startForeground() {
        let active = ActiveSince()
        follow {
            await withDiscardingTaskGroup { group in
                for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification) {  // 晚订：启动那次激活由启动路径做，早订会收到它、启动时多做一遍
                    active.date = .now
                    // 主线程隔离的函数值作子任务，按加入的先后排上主线程；写成 `{ @MainActor in … }` 闭包时 Swift 6.4 的区域隔离检查报内部错误
                    let steps: [@MainActor @Sendable () async -> Void] = [self.handleActivation, self.refreshAlerts, self.captures.drainCaptures, self.resendSnapshots]
                    for step in steps { group.addTask(operation: step) }
                }
            }
        }
        startSessionAlerts(since: active)
    }

    /// App 来到前台时记一次他来到这台、连上门铃：起来时已在前台的当场一次，之后每次 `willEnterForeground`（他点开的冷启动也发，推送在后台叫起来的不发）。
    /// 按回到前台而不是变活跃：拉下控制中心再收起这类短暂失活不算离开过这台。当场订上：`notifications(named:)` 要等任务跑起来才订，会漏掉启动那一次。
    private func followFront(_ viewer: ViewerKeeper) {
        let (fronts, front) = AsyncStream<Void>.makeStream()
        if UIApplication.shared.isInFront { front.yield() }
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { _ in front.yield() }
        follow {
            for await _ in fronts {
                self.speechClock.returned()
                self.relay?.resume()
                await viewer.arrive()
            }
        }
    }

    private func refreshAlerts() async {
        await alerts?.refresh()
        await alerts?.dismissSeen(sessionFeed.marks)
    }

    private func startSessionAlerts(since active: ActiveSince) {
        follow {
            var tracker = SessionAlertTracker()
            for await live in Observations({ self.sessionFeed.live }) {
                let alerts = tracker.alerts(for: live, cue: self.sessionFeed.cue, since: active.date)
                guard UIApplication.shared.applicationState == .active, !alerts.isEmpty else { continue }
                var reaching: [SessionAlert] = []
                for alert in alerts { if case .alert = await self.reach(.session(alert.session, alert.kind)) { reaching.append(alert) } }
                if let alert = reaching.last(where: { $0.kind == .waitingForUser }) ?? reaching.last { self.post(alert) }
            }
        }
    }
}

private final class ActiveSince {
    var date = Date()
}

extension UIApplication {
    /// 此刻在不在前台。不读 `applicationState`：服务在 UIKit 定下它之前就起来了，那时读到的是默认值 active，
    /// 推送在后台叫起来的也成了在前台（记成他来到这台，Mac 那头就当他去了手机；后台的慢一轮被记成卡住）。场景连上之前没有前台的场景，读出来就是不在。
    var isInFront: Bool { connectedScenes.contains { [.foregroundActive, .foregroundInactive].contains($0.activationState) } }
}
#endif
