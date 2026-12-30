import CueStore
import Foundation

extension AppServices {
    /// 起来时与之后每天清一次。先拉到最新再清：删掉的不会回来，要不要删得看别的设备刚写的；没拉成的一小时后再来。
    func startDailyCleanup() {
        follow { [weak self, store, syncing, timing] in
            while !Task.isCancelled {
                let started = timing.now()
                let pulled = (try? await syncing.engine?.syncNow())?.caughtUp ?? false
                var wake = started.addingTimeInterval(pulled || syncing.standsAlone ? 86_400 : 3_600)
                if pulled {
                    do {
                        if let next = try await store.deleteExpiredDeliveries(pulledAt: started) { wake = min(wake, next) }
                    } catch {
                        Self.log.error("到期的投送请求没能清掉：\(error.localizedDescription, privacy: .public)")
                    }
                    do {
                        try await store.purgeCollectedEmptyTasks()
                    } catch {
                        Self.log.error("回收站里到期的空任务没能清掉：\(error.localizedDescription, privacy: .public)")
                    }
                }
                if pulled || syncing.standsAlone { await self?.removeStrayFiles() }
                guard (try? await timing.sleepUntil(wake)) != nil else { return }
            }
        }
    }

    private func removeStrayFiles() async {
        do {
            let removed = try await store.removeStrayFiles(drafts: settings.draftTexts)
            if removed > 0 { Self.log.notice("清掉了 \(removed, privacy: .public) 个没用上或到期的附件文件") }
        } catch {
            Self.log.error("没用上或到期的附件文件没能清掉：\(error.localizedDescription, privacy: .public)")
        }
    }
}
