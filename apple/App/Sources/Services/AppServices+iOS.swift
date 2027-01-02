#if os(iOS)
import CueStore
import Foundation
import SwiftUI

extension AppServices {
    func start() {
        startCaptureIngest()
        startThumbs()
        startDailyCleanup()
        startSnapshots()
        startSync()
        startRelay()
        startSpeechClock()
        startSessionFeed()
        startAccountQuotas()
        startForeground()
        follow(stopping: { String(localized: "这台设备打开的页面已停止同步到 Mac") }) { [viewer] in try await viewer.keep() }
        followFront(viewer)
        followMacLapses()
        startDiagnostics()
        follow { for await ready in Observations({ self.knowsActivityState }) where ready { await self.cueActivity?.syncReady() } }
    }

    private func startForeground() {
        follow {
            await withDiscardingTaskGroup { group in
                for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification) {  // 晚订：启动那次激活由启动路径做，早订会收到它、启动时多做一遍
                    self.sessionFeed.arrived = .now
                    // 主线程隔离的函数值作子任务，按加入的先后排上主线程；写成 `{ @MainActor in … }` 闭包时 Swift 6.4 的区域隔离检查报内部错误
                    let steps: [@MainActor @Sendable () async -> Void] = [self.handleActivation, self.refreshAlerts, self.captures.drainCaptures, self.resendSnapshots]
                    for step in steps { group.addTask(operation: step) }
                }
            }
        }
        startSessionAlerts()
    }

    /// App 来到前台时记一次他来到这台、连上门铃：起来时已在前台的当场一次，之后每次 `willEnterForeground`（他点开的冷启动也发，推送在后台叫起来的不发）。
    /// 按回到前台而不是变活跃：拉下控制中心再收起这类短暂失活不算离开过这台。当场订上：`notifications(named:)` 要等任务跑起来才订，会漏掉启动那一次。
    /// 来与走当场记进 `Hearing`，走时界面也当场重读：离开那一声返回后系统就拍切换快照，回来先看到的是它。
    private func followFront(_ viewer: ViewerKeeper) {
        let (fronts, front) = AsyncStream<Void>.makeStream()
        func on(_ name: Notification.Name, _ body: @escaping @MainActor (AppServices) -> Void) {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { if let self { body(self) } }
            }
        }
        let arrived: @MainActor (AppServices) -> Void = {
            $0.store.arrived()
            front.yield()
        }
        if UIApplication.shared.isInFront { arrived(self) }
        on(UIApplication.willEnterForegroundNotification, arrived)
        on(UIApplication.didEnterBackgroundNotification) { $0.left() }
        follow {
            for await _ in fronts {
                self.speechClock.returned()
                self.relay?.resume()
                await viewer.arrive()
            }
        }
    }

    private func left() {
        let done = BackgroundWork.begin()
        store.left()
        withTransaction(\.disablesAnimations, true) {
            sessionFeed.reread()
            NotificationCenter.default.post(name: CueStore.reread, object: store)
        }
        Task {
            await prepareForBackground()
            done()
        }
    }

    /// 一台 Mac 的租期到了还没收到续期：门铃没响、没开着会话页时没有谁再拉，这里补一次，拉完才说得准它还在不在（`Hearing`）。
    private func followMacLapses() {
        follow(stopping: { String(localized: "Mac 的在线状态已停止更新，可能不准") }) {
            for try await lapse in self.store.observe({ try $0.nextMacLapse() }) {
                guard let lapse else { continue }
                try await self.timing.sleepUntil(lapse)
                if try await self.store.nextMacLapse() == lapse { await self.syncing.syncNow() }
            }
        }
    }

    private func refreshAlerts() async {
        await alerts?.refresh()
        await alerts?.dismissSeen()
    }

    /// 正开着的那条会话停下：页上看得见，只震一下；别的到得了他的弹提示条，也震一下。
    private func startSessionAlerts() {
        sessionFeed.arrived = .now
        follow {
            for await stops in self.sessionFeed.stops() {
                guard self.watched else { continue }
                let open = Set(self.viewer.viewing.sessions.map(\.id))
                if !open.isDisjoint(with: stops.failed) {
                    self.stage.feel(.error)
                } else if let alert = stops.alerts.last(where: { $0.fresh && open.contains($0.session) }), let feel = alert.change.mark.feel {
                    self.stage.feel(feel)
                }
                var reaching: [SessionAlert] = []
                for alert in stops.alerts { if case .alert = await self.reach(.session(alert.session, alert.kind)) { reaching.append(alert) } }
                if let alert = reaching.last(where: { $0.kind == .waitingForUser }) ?? reaching.last { self.post(alert) }
            }
        }
    }
}

extension UIApplication {
    /// 此刻在不在前台。不读 `applicationState`：服务在 UIKit 定下它之前就起来了，那时读到的是默认值 active，
    /// 推送在后台叫起来的也成了在前台（记成他来到这台，Mac 那头就当他去了手机；后台的慢一轮被记成卡住）。场景连上之前没有前台的场景，读出来就是不在。
    var isInFront: Bool { connectedScenes.contains { [.foregroundActive, .foregroundInactive].contains($0.activationState) } }
}
#endif
